// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of the pure uplink logic (router/lib/orbo/wan.uc): the WizardInternet → UCI ops
// generators (mwan3 failover/balance, WWAN zone), status, detect parsing and the scan merge.

'use strict';

import { test, eq, ok, done } from 't';
import * as W from 'orbo.wan';
import * as L from 'orbo.safeapply';

/* ── fixtures ────────────────────────────────────────────────────────── */

function sec(type_, name, i, values) {
	return { '.type': type_, '.name': name, '.index': i, ...(values ?? {}) };
}

/** A stock OpenWrt 25.12 router with mwan3 installed (its shipped /etc/config/mwan3, trimmed). */
function stock() {
	return {
		network: {
			loopback: sec('interface', 'loopback', 0, { device: 'lo', proto: 'static' }),
			lan: sec('interface', 'lan', 1, { device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1/24' }),
			wan: sec('interface', 'wan', 2, { device: 'wan', proto: 'dhcp' }),
			wan6: sec('interface', 'wan6', 3, { device: 'wan', proto: 'dhcpv6' }),
		},
		wireless: {
			radio0: sec('wifi-device', 'radio0', 0, { band: '2g', disabled: '1' }),
			radio1: sec('wifi-device', 'radio1', 1, { band: '5g' }),
		},
		firewall: {
			cfg01: sec('defaults', 'cfg01', 0, {}),
			cfg02: sec('zone', 'cfg02', 1, { name: 'lan', network: ['lan'] }),
			cfg03: sec('zone', 'cfg03', 2, { name: 'wan', network: ['wan', 'wan6'], masq: '1' }),
			cfg04: sec('forwarding', 'cfg04', 3, { src: 'lan', dest: 'wan' }),
		},
		mwan3: {
			globals: sec('globals', 'globals', 0, { mmx_mask: '0x3F00' }),
			wan: sec('interface', 'wan', 1, { enabled: '1', track_ip: ['1.0.0.1', '1.1.1.1', '208.67.222.222', '208.67.220.220'], family: 'ipv4', reliability: '2' }),
			wan6: sec('interface', 'wan6', 2, { enabled: '0', family: 'ipv6' }),
			wan_m1_w3: sec('member', 'wan_m1_w3', 3, { interface: 'wan', metric: '1', weight: '3' }),
			balanced: sec('policy', 'balanced', 4, { use_member: ['wan_m1_w3', 'wanb_m1_w3'] }),
			https: sec('rule', 'https', 5, { sticky: '1', dest_port: '443', proto: 'tcp', use_policy: 'balanced' }),
			default_rule_v4: sec('rule', 'default_rule_v4', 6, { dest_ip: '0.0.0.0/0', use_policy: 'balanced', family: 'ipv4' }),
			default_rule_v6: sec('rule', 'default_rule_v6', 7, { dest_ip: '::/0', use_policy: 'balanced', family: 'ipv6' }),
		},
		orbo: { main: sec('orbo', 'main', 0, {}) },
	};
}

/** Applies ops to a snapshot the way rpcd stages them (anonymous adds get cfgNN names). */
function apply_ops(cfg, ops) {
	const c = json(sprintf('%J', cfg));
	let n = 100;

	for (let op in ops) {
		c[op.config] ??= {};
		const conf = c[op.config];

		if (op.op == 'add') {
			const name = op.name ?? sprintf('cfg%d', n++);

			conf[name] = sec(op.type, name, length(keys(conf)), op.values);
		}
		else if (op.op == 'set') {
			for (let k, v in op.values) {
				if ((type(v) == 'string' && !length(v)) || (type(v) == 'array' && !length(v)))
					delete conf[op.section][k];
				else
					conf[op.section][k] = v;
			}
		}
		else if (op.op == 'delete')
			delete conf[op.section];
	}

	return c;
}

function find_op(ops, config, section) {
	for (let op in ops)
		if (op.config == config && (op.section ?? op.name) == section)
			return op;

	return null;
}

const DUAL = {
	mode: 'dual',
	uplinks: [
		{ interface: 'wan', name: 'Fiber', proto: 'dhcp' },
		{ interface: 'wan2', name: 'Cable', proto: 'dhcp' },
	],
	dual: {
		policy: 'failover',
		members: [{ interface: 'wan', metric: 1, weight: 3 }, { interface: 'wan2', metric: 2, weight: 1 }],
		track_ip: ['1.1.1.1', '9.9.9.9'],
		interval: 5,
		down: 3,
	},
};

const PORTS = { wan: 'wan', wan2: 'lan1' };

function plan(over) {
	return { ...json(sprintf('%J', DUAL)), ...over };
}

/** Ops must pass the safe-apply validation, against the snapshot they were built from. */
function stageable(cfg, ops) {
	eq(L.validate_ops(ops, 'Setup wizard'), null, 'validate_ops');

	const existing = {};

	for (let c in L.configs_of(ops))
		existing[c] = keys(cfg[c] ?? {});

	eq(L.validate_against(ops, existing), null, 'validate_against');
}

/* ── generators: dual WAN ────────────────────────────────────────────── */

test('dual failover: uplinks, zone, mwan3 interfaces, members, policy, rules', () => {
	const cfg = stock();
	const ops = W.internet_plan_ops(cfg, DUAL, PORTS);

	stageable(cfg, ops);

	eq(find_op(ops, 'network', 'wan'), { op: 'set', config: 'network', section: 'wan', values: { metric: '10' } });
	eq(find_op(ops, 'network', 'wan2'), { op: 'add', config: 'network', type: 'interface', name: 'wan2', values: { proto: 'dhcp', metric: '20', device: 'lan1' } });
	eq(find_op(ops, 'orbo', 'wan'), { op: 'add', config: 'orbo', type: 'uplink', name: 'wan', values: { name: 'Fiber' } });
	eq(find_op(ops, 'orbo', 'wan2'), { op: 'add', config: 'orbo', type: 'uplink', name: 'wan2', values: { name: 'Cable' } });
	eq(find_op(ops, 'firewall', 'cfg03'), { op: 'set', config: 'firewall', section: 'cfg03', values: { network: ['wan', 'wan6', 'wan2'] } });

	eq(find_op(ops, 'mwan3', 'wan'), { op: 'set', config: 'mwan3', section: 'wan', values: {
		track_ip: ['1.1.1.1', '9.9.9.9'], reliability: '1', interval: '5', down: '3', up: '3',
	} }, 'existing interface: only what differs');
	eq(find_op(ops, 'mwan3', 'wan2'), { op: 'add', config: 'mwan3', type: 'interface', name: 'wan2', values: {
		enabled: '1', family: 'ipv4', track_ip: ['1.1.1.1', '9.9.9.9'], reliability: '1', interval: '5', down: '3', up: '3',
	} });
	eq(find_op(ops, 'mwan3', 'wan_m1_w3'), null, 'stock member already matches');
	eq(find_op(ops, 'mwan3', 'wan2_m2_w1'), { op: 'add', config: 'mwan3', type: 'member', name: 'wan2_m2_w1', values: { interface: 'wan2', metric: '2', weight: '1' } });
	eq(find_op(ops, 'mwan3', 'failover'), { op: 'add', config: 'mwan3', type: 'policy', name: 'failover', values: { use_member: ['wan_m1_w3', 'wan2_m2_w1'], last_resort: 'default' } });

	for (let r in ['default_rule_v4', 'default_rule_v6', 'https'])
		eq(find_op(ops, 'mwan3', r), { op: 'set', config: 'mwan3', section: r, values: { use_policy: 'failover' } }, r);

	eq(find_op(ops, 'wireless', 'wwan'), null, 'no wwan: nothing to remove');
});

test('balance with weights 3:1 on the same metric', () => {
	const cfg = stock();
	const p = plan({ dual: { ...DUAL.dual, policy: 'balance', members: [{ interface: 'wan', metric: 1, weight: 3 }, { interface: 'wan2', metric: 1, weight: 1 }] } });
	const ops = W.internet_plan_ops(cfg, p, PORTS);

	stageable(cfg, ops);
	eq(find_op(ops, 'mwan3', 'wan2_m1_w1')?.values, { interface: 'wan2', metric: '1', weight: '1' });
	eq(find_op(ops, 'mwan3', 'balanced'), { op: 'set', config: 'mwan3', section: 'balanced', values: { use_member: ['wan_m1_w3', 'wan2_m1_w1'], last_resort: 'default' } });
	eq(find_op(ops, 'mwan3', 'default_rule_v4'), null, 'the stock rules already use balanced');
});

test('ops are idempotent: building again on the result changes nothing', () => {
	for (let p in [DUAL, plan({ dual: { ...DUAL.dual, policy: 'balance' } }), plan({ mode: 'wwan', uplinks: [], wwan: { radio: 'radio1', ssid: 'Cafe', hidden: false, encryption: 'psk2', key: 'espresso-2026', backup: false } })]) {
		const cfg = stock();
		const after = apply_ops(cfg, W.internet_plan_ops(cfg, p, PORTS));

		eq(W.internet_plan_ops(after, p, PORTS), [], p.mode + '/' + (p.dual?.policy ?? '-'));
	}
});

test('switching failover → balance only touches the policy side', () => {
	const cfg = apply_ops(stock(), W.internet_plan_ops(stock(), DUAL, PORTS));
	const p = plan({ dual: { ...DUAL.dual, policy: 'balance', members: [{ interface: 'wan', metric: 1, weight: 3 }, { interface: 'wan2', metric: 1, weight: 1 }] } });
	const ops = W.internet_plan_ops(cfg, p, PORTS);

	stageable(cfg, ops);
	eq(map(ops, (o) => `${o.op} ${o.config}.${o.section ?? o.name}`), [
		'add mwan3.wan2_m1_w1',
		'set mwan3.balanced',
		'set mwan3.default_rule_v4',
		'set mwan3.default_rule_v6',
		'set mwan3.https',
	]);
});

test('mwan3 without its stock rules gets a default_rule_v4', () => {
	const cfg = stock();

	delete cfg.mwan3.default_rule_v4;
	delete cfg.mwan3.default_rule_v6;
	delete cfg.mwan3.https;

	const ops = W.internet_plan_ops(cfg, DUAL, PORTS);

	eq(find_op(ops, 'mwan3', 'default_rule_v4'), { op: 'add', config: 'mwan3', type: 'rule', name: 'default_rule_v4', values: { dest_ip: '0.0.0.0/0', family: 'ipv4', use_policy: 'failover' } });
	stageable(cfg, ops);
});

/* ── generators: single uplink, protos ───────────────────────────────── */

test('single uplink after dual: mwan3 kept (failover still uses wan), wan2 and its mwan3 interface off', () => {
	const cfg = apply_ops(stock(), W.internet_plan_ops(stock(), DUAL, PORTS));
	const ops = W.internet_plan_ops(cfg, { mode: 'single', uplinks: [{ interface: 'wan', name: 'Fiber', proto: 'dhcp' }] }, { wan: 'wan' });

	stageable(cfg, ops);
	eq(map(ops, (o) => `${o.op} ${o.config}.${o.section ?? o.name}`), ['set network.wan2', 'set mwan3.wan2']);
	eq(find_op(ops, 'network', 'wan2').values, { disabled: '1' });
	eq(find_op(ops, 'mwan3', 'wan2').values, { enabled: '0' });
});

test('single uplink on the stock config leaves mwan3 alone', () => {
	eq(filter(W.internet_plan_ops(stock(), { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] }, { wan: 'wan' }), (o) => o.config == 'mwan3'), []);
});

test('single uplink the default policy does not use: policy single with last_resort default', () => {
	const cfg = stock();

	cfg.mwan3.default_rule_v4.use_policy = 'wanb_only';
	cfg.mwan3.wanb_only = sec('policy', 'wanb_only', 9, { use_member: ['wanb_m1_w2'] });

	const ops = W.internet_plan_ops(cfg, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] }, { wan: 'wan' });

	stageable(cfg, ops);
	eq(find_op(ops, 'mwan3', 'wan')?.values, { reliability: '1' });
	eq(find_op(ops, 'mwan3', 'wan_m1_w1')?.values, { interface: 'wan', metric: '1', weight: '1' });
	eq(find_op(ops, 'mwan3', 'single'), { op: 'add', config: 'mwan3', type: 'policy', name: 'single', values: { use_member: ['wan_m1_w1'], last_resort: 'default' } });
	eq(find_op(ops, 'mwan3', 'default_rule_v4')?.values, { use_policy: 'single' });
	eq(find_op(ops, 'mwan3', 'https')?.values, { use_policy: 'single' });
});

test('single uplink without mwan3 config: no mwan3 ops', () => {
	const cfg = stock();

	delete cfg.mwan3;

	const ops = W.internet_plan_ops(cfg, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] }, { wan: 'wan' });

	eq(filter(ops, (o) => o.config == 'mwan3'), []);
	eq(ops, [{ op: 'set', config: 'network', section: 'wan', values: { metric: '10' } }]);
});

test('pppoe with a VLAN, static and 4G modem uplinks', () => {
	const cfg = stock();
	let ops = W.internet_plan_ops(cfg, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'pppoe', pppoe: { username: 'fti/abc', password: 's3cret', vlan: 835 } }] }, { wan: 'wan' });

	eq(find_op(ops, 'network', 'wan')?.values, { proto: 'pppoe', metric: '10', username: 'fti/abc', password: 's3cret', device: 'wan.835' });

	ops = W.internet_plan_ops(cfg, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'static', static: { address: '84.12.53.201', mask: 24, gateway: '84.12.53.1', dns: ['1.1.1.1'] } }] }, { wan: 'wan' });
	eq(find_op(ops, 'network', 'wan')?.values, { proto: 'static', metric: '10', ipaddr: '84.12.53.201/24', gateway: '84.12.53.1', dns: ['1.1.1.1'] });

	ops = W.internet_plan_ops(cfg, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'modem', modem: { device: '/sys/devices/usb2/2-1', apn: 'internet', pin: '1234' } }] }, { wan: 'wan' });
	eq(find_op(ops, 'network', 'wan')?.values, { proto: 'modemmanager', metric: '10', apn: 'internet', pincode: '1234', device: '/sys/devices/usb2/2-1' });

	// Back to DHCP clears what the other protos left.
	const pppoe = apply_ops(cfg, W.internet_plan_ops(cfg, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'pppoe', pppoe: { username: 'u', password: 'p' } }] }, { wan: 'wan' }));

	ops = W.internet_plan_ops(pppoe, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] }, { wan: 'wan' });
	eq(find_op(ops, 'network', 'wan')?.values, { proto: 'dhcp', username: '', password: '' });
});

/* ── generators: WWAN ────────────────────────────────────────────────── */

const WWAN = { radio: 'radio0', ssid: 'Cafe Wi-Fi', hidden: false, encryption: 'sae-mixed', key: 'espresso-2026', backup: false };

test('wwan only: sta interface, DHCP network, own zone with masquerade, lan forwarding', () => {
	const cfg = stock();
	const ops = W.internet_plan_ops(cfg, { mode: 'wwan', uplinks: [], wwan: WWAN }, {});

	stageable(cfg, ops);
	eq(find_op(ops, 'wireless', 'wwan'), { op: 'add', config: 'wireless', type: 'wifi-iface', name: 'wwan', values: {
		device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Cafe Wi-Fi', encryption: 'sae-mixed', key: 'espresso-2026',
	} });
	eq(find_op(ops, 'wireless', 'radio0'), { op: 'set', config: 'wireless', section: 'radio0', values: { disabled: '' } }, 'radio enabled');
	eq(find_op(ops, 'network', 'wwan'), { op: 'add', config: 'network', type: 'interface', name: 'wwan', values: { proto: 'dhcp', metric: '30' } });
	eq(find_op(ops, 'firewall', 'orbo_wwan'), { op: 'add', config: 'firewall', type: 'zone', name: 'orbo_wwan', values: {
		name: 'wwan', network: ['wwan'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1',
	} });
	eq(find_op(ops, 'firewall', 'orbo_lan_wwan')?.values, { src: 'lan', dest: 'wwan' });
	eq(find_op(ops, 'firewall', 'cfg03'), null, 'wwan stays out of the wan zone');
	eq(find_op(ops, 'mwan3', 'wwan')?.values, { enabled: '1', family: 'ipv4', track_ip: W.TRACK_DEFAULT, reliability: '1' });
	eq(find_op(ops, 'mwan3', 'wan'), { op: 'set', config: 'mwan3', section: 'wan', values: { enabled: '0' } });
	eq(find_op(ops, 'mwan3', 'single')?.values, { use_member: ['wwan_m1_w1'], last_resort: 'default' });
});

test('wwan: open network, pinned BSSID, existing zone reused, removal', () => {
	const cfg = stock();

	cfg.firewall.cfg05 = sec('zone', 'cfg05', 4, { name: 'wwan', network: ['wwan'], input: 'ACCEPT' });
	cfg.firewall.cfg06 = sec('forwarding', 'cfg06', 5, { src: 'lan', dest: 'wwan' });

	const ops = W.internet_plan_ops(cfg, { mode: 'wwan', uplinks: [], wwan: { ...WWAN, encryption: 'none', key: 'ignored', bssid: '02:11:22:33:44:55' } }, {});

	eq(find_op(ops, 'wireless', 'wwan').values.key, null, 'no key on an open network');
	eq(find_op(ops, 'wireless', 'wwan').values.bssid, '02:11:22:33:44:55');
	eq(find_op(ops, 'firewall', 'cfg05')?.values, { input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' });
	eq(find_op(ops, 'firewall', 'orbo_wwan'), null);
	eq(find_op(ops, 'firewall', 'orbo_lan_wwan'), null);

	const joined = apply_ops(cfg, ops);
	const off = W.internet_plan_ops(joined, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] }, { wan: 'wan' });

	eq(find_op(off, 'wireless', 'wwan'), { op: 'delete', config: 'wireless', section: 'wwan' });
	eq(find_op(off, 'network', 'wwan'), { op: 'set', config: 'network', section: 'wwan', values: { disabled: '1' } });
	eq(find_op(off, 'mwan3', 'wwan'), { op: 'set', config: 'mwan3', section: 'wwan', values: { enabled: '0' } });
});

test('dual with wwan as third backup: wwan is the last mwan3 member', () => {
	const cfg = stock();
	const p = plan({ wwan: { ...WWAN, backup: true } });

	p.dual.members = [...p.dual.members, { interface: 'wwan', metric: 3, weight: 1 }];

	const ops = W.internet_plan_ops(cfg, p, PORTS);

	stageable(cfg, ops);
	eq(find_op(ops, 'mwan3', 'failover')?.values.use_member, ['wan_m1_w3', 'wan2_m2_w1', 'wwan_m3_w1']);
	eq(find_op(ops, 'mwan3', 'wwan')?.values.track_ip, ['1.1.1.1', '9.9.9.9']);
	ok(find_op(ops, 'firewall', 'orbo_wwan'), 'own zone');
});

test('the builder accepts the wizard sharing it: earlier ops are merged, not repeated', () => {
	const cfg = stock();
	const b = W.builder(cfg);

	// What the wizard's port step would do first.
	b.ensure('network', 'interface', 'wan2', { device: 'lan1' });
	W.internet_ops(b, DUAL, PORTS);

	const ops = b.ops();

	eq(length(filter(ops, (o) => o.config == 'network' && (o.section ?? o.name) == 'wan2')), 1);
	eq(find_op(ops, 'network', 'wan2').values, { device: 'lan1', proto: 'dhcp', metric: '20' });
	stageable(cfg, ops);
});

/* ── status ──────────────────────────────────────────────────────────── */

const DUMP = {
	interface: [
		{ interface: 'lan', up: true },
		{ interface: 'wan', up: true, uptime: 3600, l3_device: 'wan', device: 'wan',
			'ipv4-address': [{ address: '84.12.53.201', mask: 24 }],
			route: [{ target: '0.0.0.0', mask: 0, nexthop: '84.12.53.1' }], 'dns-server': ['84.12.0.1', '84.12.0.2'] },
		{ interface: 'wan6', up: true, 'ipv6-prefix': [{ address: '2a01:e0a:1f2:7c40::', mask: 56 }] },
		{ interface: 'wan2', up: true, uptime: 60, 'ipv4-address': [{ address: '10.0.3.15', mask: 24 }],
			route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.0.3.2' }], 'dns-server': ['10.0.3.3'] },
		{ interface: 'wwan', up: false, device: 'phy0-sta0' },
	],
};

function dual_cfg(policy) {
	const p = policy == 'balance'
		? plan({ dual: { ...DUAL.dual, policy: 'balance', members: [{ interface: 'wan', metric: 1, weight: 3 }, { interface: 'wan2', metric: 1, weight: 1 }] } })
		: DUAL;

	return apply_ops(stock(), W.internet_plan_ops(stock(), p, PORTS));
}

test('status: failover, both online → wan2 is standby', () => {
	const cfg = dual_cfg('failover');

	cfg.orbo.port_lan1 = sec('port', 'port_lan1', 5, { label: '2' });

	eq(W.overview(cfg, DUMP, { wan: 'online', wan2: 'online' }, []), {
		uplinks: [
			{ interface: 'wan', proto: 'dhcp', up: true, dns: ['84.12.0.1', '84.12.0.2'], name: 'Fiber', device: 'wan', port: 'wan', uptime: 3600,
				ipv4: { address: '84.12.53.201', mask: 24, gateway: '84.12.53.1' }, ipv6_prefix: { address: '2a01:e0a:1f2:7c40::', mask: 56 }, mwan3: 'online' },
			{ interface: 'wan2', proto: 'dhcp', up: true, dns: ['10.0.3.3'], name: 'Cable', device: 'lan1', port: '2', uptime: 60,
				ipv4: { address: '10.0.3.15', mask: 24, gateway: '10.0.3.2' }, mwan3: 'standby' },
		],
		modems: [],
		policy: 'failover',
	});
});

test('status: wan offline in mwan3 → wan2 carries the traffic', () => {
	const r = W.overview(dual_cfg('failover'), DUMP, { wan: 'offline', wan2: 'online' }, []);

	eq(map(r.uplinks, (u) => [u.interface, u.up, u.mwan3]), [['wan', true, 'offline'], ['wan2', true, 'online']]);
});

test('status: balance → both online; connecting/disconnecting; no track file', () => {
	const cfg = dual_cfg('balance');

	eq(W.overview(cfg, DUMP, { wan: 'online', wan2: 'disconnecting' }, []).policy, 'balance');
	eq(W.mwan3_states(cfg, { wan: 'online', wan2: 'disconnecting' }, { wan: true, wan2: true }), { wan: 'online', wan2: 'online' });
	eq(W.mwan3_states(cfg, { wan: 'connecting' }, { wan: true, wan2: true }), { wan: 'offline', wan2: 'online' });
	eq(W.mwan3_states(cfg, { wan: 'online', wan2: 'online' }, { wan: false, wan2: true }), { wan: 'offline', wan2: 'online' }, 'netifd down wins');
});

test('status: bridge mode (#282): wwan with mwan3 off follows netifd', () => {
	const cfg = { network: { relay: sec('interface', 'relay', 9, { proto: 'relay', network: ['lan', 'wwan'] }) },
		mwan3: { wwan: sec('interface', 'wwan', 3, { enabled: '0' }), wan: sec('interface', 'wan', 1, { enabled: '0' }) } };

	eq(W.mwan3_states(cfg, {}, { wwan: true, wan: true }), { wan: 'disabled', wwan: 'online' });
	eq(W.mwan3_states(cfg, {}, { wwan: false }), { wan: 'disabled', wwan: 'offline' });
	cfg.network.relay.disabled = '1';
	eq(W.mwan3_states(cfg, {}, { wwan: true }).wwan, 'disabled', 'router mode: mwan3 off means not in use');
});

test('status: disabled uplinks, wwan device, modems, no mwan3', () => {
	const cfg = stock();

	delete cfg.mwan3;
	cfg.network.wan2 = sec('interface', 'wan2', 9, { proto: 'dhcp', disabled: '1' });
	cfg.network.wwan = sec('interface', 'wwan', 10, { proto: 'dhcp' });

	const modem = { device: '/sys/devices/usb2/2-1', model: 'Quectel EM12', pin_required: true };

	eq(W.overview(cfg, DUMP, {}, [modem]), {
		uplinks: [
			{ interface: 'wan', proto: 'dhcp', up: true, dns: ['84.12.0.1', '84.12.0.2'], device: 'wan', port: 'wan', uptime: 3600,
				ipv4: { address: '84.12.53.201', mask: 24, gateway: '84.12.53.1' }, ipv6_prefix: { address: '2a01:e0a:1f2:7c40::', mask: 56 } },
			{ interface: 'wwan', proto: 'dhcp', up: false, dns: [], device: 'phy0-sta0' },
		],
		modems: [modem],
	});
	eq(W.overview(stock(), DUMP, {}, null).policy, 'balance', 'stock mwan3 rule');
	eq(W.overview(dual_cfg('failover'), null, {}, []).uplinks[0].up, false, 'no netifd dump');
});

test('live_overview: config from a cursor, mwan3track STATUS files (#217)', () => {
	const cfg = dual_cfg('failover');
	const cur = { get_all: (c) => cfg[c] };
	const files = { '/var/run/mwan3track/wan/STATUS': 'offline\n', '/var/run/mwan3track/wan2/STATUS': 'online\n' };
	const fs = { readfile: (p) => files[p] };
	const r = W.live_overview(fs, cur, DUMP);

	eq(map(r.uplinks, (u) => [u.interface, u.mwan3]), [['wan', 'offline'], ['wan2', 'online']]);
	eq(r.policy, 'failover');
	eq(W.live_overview(fs, { get_all: () => null }, DUMP), null, 'no network config');
});

test('status: speed from the newest speed test of each uplink (#199)', () => {
	const results = [
		{ ts: 100, iface: 'wan', down_bps: 900000000, up_bps: 300000000 },
		{ ts: 200, iface: 'wan', down_bps: 930000000, up_bps: 310000000 },
		{ ts: 150, iface: 'wwan', down_bps: 54000000, up_bps: 12000000 },
		{ ts: 300, iface: 'lan', down_bps: 1, up_bps: 1 },
		{ ts: 'x', iface: 'wan', down_bps: 1, up_bps: 1 },
		null,
	];

	eq(W.speeds_of(results), { wan: { down: 930000000, up: 310000000 }, wwan: { down: 54000000, up: 12000000 } });
	eq(W.speeds_of(null), {});

	const cfg = stock();

	cfg.network.wwan = sec('interface', 'wwan', 10, { proto: 'dhcp' });

	const r = W.overview(cfg, DUMP, {}, [], results);

	eq(map(r.uplinks, (u) => [u.interface, u.speed]), [
		['wan', { down: 930000000, up: 310000000 }],
		['wwan', { down: 54000000, up: 12000000 }],
	]);
	eq(W.overview(cfg, DUMP, {}, []).uplinks[0].speed, null, 'never tested');
});

test('status: policies named by Orbo or inferred', () => {
	const cfg = stock();

	cfg.mwan3.default_rule_v4.use_policy = 'single';
	eq(W.mwan3_policy(cfg), null);
	cfg.mwan3.default_rule_v4.use_policy = 'wan_wanb';
	cfg.mwan3.wan_wanb = sec('policy', 'wan_wanb', 9, { use_member: ['wan_m1_w3', 'wanb_m2_w2'] });
	cfg.mwan3.wanb_m2_w2 = sec('member', 'wanb_m2_w2', 10, { interface: 'wanb', metric: '2', weight: '2' });
	eq(W.mwan3_policy(cfg), 'failover');
	eq(W.proto_of('modemmanager'), 'modem');
	eq(W.proto_of('qmi'), 'modem');
	eq(W.proto_of(null), 'dhcp');
});

test('modems from mmcli -J', () => {
	eq(W.modem_paths({ 'modem-list': ['/org/freedesktop/ModemManager1/Modem/0'] }), ['/org/freedesktop/ModemManager1/Modem/0']);
	eq(W.modem_paths(null), []);
	eq(W.modem_info({ modem: { generic: { device: '/sys/devices/platform/usb2/2-1', manufacturer: 'Quectel', model: 'EM12-G', 'unlock-required': 'sim-pin' } } }),
		{ device: '/sys/devices/platform/usb2/2-1', model: 'Quectel EM12-G', pin_required: true });
	eq(W.modem_info({ modem: { generic: { device: '/sys/x', manufacturer: '--', model: '--', 'unlock-required': '--' } } }), { device: '/sys/x' });
	eq(W.modem_info({}), null);
});

/* ── detect ──────────────────────────────────────────────────────────── */

test('dhcp probe output', () => {
	const out = '{"event":"deconfig","interface":"eth1"}\n' +
		'{"event":"bound","interface":"eth1","ip":"10.0.2.15","subnet":"255.255.255.0","mask":"24","router":"10.0.2.2","dns":"10.0.2.3 10.0.2.4"}\n';

	eq(W.parse_dhcp_probe(out), { address: '10.0.2.15', mask: 24, dns: ['10.0.2.3', '10.0.2.4'], gateway: '10.0.2.2' });
	eq(W.parse_dhcp_probe('{"event":"bound","ip":"84.12.53.201","subnet":"255.255.252.0"}'), { address: '84.12.53.201', mask: 22, dns: [] });
	eq(W.parse_dhcp_probe('{"event":"deconfig"}\n{"event":"leasefail"}\n'), null);
	eq(W.parse_dhcp_probe('garbage\n'), null);
	eq(W.parse_dhcp_probe(null), null);
});

test('pppoe-discovery output', () => {
	eq(W.parse_pppoe('Access-Concentrator: BAS-PARIS-01\nService-Name: \nAC-Ethernet-Address: 00:11:22:33:44:55\n'), { ac: 'BAS-PARIS-01' });
	eq(W.parse_pppoe('AC-Ethernet-Address: 00:11:22:33:44:55\n'), {});
	eq(W.parse_pppoe('Timeout waiting for PADO packets\n'), null);
	eq(W.parse_pppoe(null), null);
});

test('detect result and its suggestion', () => {
	const lease = { address: '10.0.2.15', mask: 24, dns: [] };

	eq(W.detect_result('eth1', true, lease, { ac: 'x' }), { device: 'eth1', carrier: true, dhcp: lease, pppoe: { ac: 'x' }, suggested: 'dhcp' });
	eq(W.detect_result('eth1', true, null, {}), { device: 'eth1', carrier: true, pppoe: {}, suggested: 'pppoe' });
	eq(W.detect_result('lan1', false, null, null), { device: 'lan1', carrier: false });
});

test('device names and masks', () => {
	for (let d in ['eth1', 'wan', 'lan1', 'wan.835', 'phy0-sta0', 'br-lan'])
		ok(W.valid_device(d), d);

	for (let d in ['', '../etc', 'a b', 'eth1;reboot', "x'y", 'averyveryverylongname', null, 5, '-x'])
		ok(!W.valid_device(d), `${d}`);

	eq(W.mask_bits('255.255.255.0'), 24);
	eq(W.mask_bits('255.255.254.0'), 23);
	eq(W.mask_bits('0.0.0.0'), 0);
	eq(W.mask_bits('255.0.255.0'), null);
	eq(W.mask_bits('255.255.255'), null);
});

/* ── wwanScan ────────────────────────────────────────────────────────── */

test('scan merge: one row per SSID, all bands, strongest first, hidden per BSSID', () => {
	const psk = { enabled: true, wpa: [2], authentication: ['psk'], ciphers: ['ccmp'] };
	const mixed = { enabled: true, wpa: [2, 3], authentication: ['psk', 'sae'], ciphers: ['ccmp'] };

	eq(W.merge_scan([
		{ radio: 'radio0', results: [
			{ ssid: 'Cafe', bssid: '02:aa:00:00:00:01', channel: 6, mhz: 2437, signal: -60, quality: 50, quality_max: 70, encryption: psk },
			{ ssid: 'Neighbour', bssid: '02:bb:00:00:00:01', channel: 11, mhz: 2462, signal: -80, quality: 30, quality_max: 70, encryption: { enabled: false } },
			{ bssid: '02:cc:00:00:00:01', channel: 1, mhz: 2412, signal: -70, quality: 40, quality_max: 70, encryption: mixed },
			{ ssid: '', bssid: '02:cc:00:00:00:02', channel: 1, mhz: 2412, signal: -75, quality: 35, quality_max: 70, encryption: mixed },
		] },
		{ radio: 'radio1', results: [
			{ ssid: 'Cafe', bssid: '02:aa:00:00:00:02', channel: 36, mhz: 5180, signal: -55, quality: 55, quality_max: 70, encryption: psk },
			{ ssid: 'Office', bssid: '02:dd:00:00:00:01', channel: 37, mhz: 6135, signal: -65, quality: 45, quality_max: 70, encryption: { enabled: true, wpa: [3], authentication: ['802.1x'] } },
		] },
	]), [
		{ ssid: 'Cafe', bssid: '02:AA:00:00:00:02', bands: ['2g', '5g'], channel: 36, signal: -55, quality: 79, encryption: 'psk2', radio: 'radio1', seen: [
			{ band: '2g', radio: 'radio0', bssid: '02:AA:00:00:00:01', channel: 6, signal: -60, quality: 71 },
			{ band: '5g', radio: 'radio1', bssid: '02:AA:00:00:00:02', channel: 36, signal: -55, quality: 79 },
		] },
		{ ssid: 'Office', bssid: '02:DD:00:00:00:01', bands: ['6g'], channel: 37, signal: -65, quality: 64, encryption: 'wpa3-eap', radio: 'radio1', seen: [
			{ band: '6g', radio: 'radio1', bssid: '02:DD:00:00:00:01', channel: 37, signal: -65, quality: 64 },
		] },
		{ bssid: '02:CC:00:00:00:01', bands: ['2g'], channel: 1, signal: -70, quality: 57, encryption: 'sae-mixed', radio: 'radio0', seen: [
			{ band: '2g', radio: 'radio0', bssid: '02:CC:00:00:00:01', channel: 1, signal: -70, quality: 57 },
		] },
		{ bssid: '02:CC:00:00:00:02', bands: ['2g'], channel: 1, signal: -75, quality: 50, encryption: 'sae-mixed', radio: 'radio0', seen: [
			{ band: '2g', radio: 'radio0', bssid: '02:CC:00:00:00:02', channel: 1, signal: -75, quality: 50 },
		] },
		{ ssid: 'Neighbour', bssid: '02:BB:00:00:00:01', bands: ['2g'], channel: 11, signal: -80, quality: 43, encryption: 'none', radio: 'radio0', seen: [
			{ band: '2g', radio: 'radio0', bssid: '02:BB:00:00:00:01', channel: 11, signal: -80, quality: 43 },
		] },
	]);
	eq(W.merge_scan([]), []);
	eq(W.merge_scan(null), []);
});

/* ── wwan band (#286) ───────────────────────────────────────────────── */

function wireless_rbr350(wwan_radio) {
	return {
		radio0: { '.type': 'wifi-device', '.name': 'radio0', '.index': 0, band: '2g', channel: '1' },
		radio1: { '.type': 'wifi-device', '.name': 'radio1', '.index': 1, band: '5g', channel: 'auto' },
		default_radio0: { '.type': 'wifi-iface', '.name': 'default_radio0', '.index': 2, device: 'radio0', mode: 'ap', ssid: 'Orbo' },
		default_radio1: { '.type': 'wifi-iface', '.name': 'default_radio1', '.index': 3, device: 'radio1', mode: 'ap', ssid: 'Orbo-5G' },
		guest: { '.type': 'wifi-iface', '.name': 'guest', '.index': 4, device: 'radio1', mode: 'ap', ssid: 'Guest', disabled: '1' },
		wwan: { '.type': 'wifi-iface', '.name': 'wwan', '.index': 5, device: wwan_radio, mode: 'sta', network: 'wwan', ssid: 'Livebox-26E0', encryption: 'sae-mixed', key: 'secret-key' },
	};
}

const WSTATUS = {
	radio0: { up: true, config: { band: '2g' }, interfaces: [{ section: 'default_radio0', ifname: 'phy0-ap0' }] },
	radio1: { up: true, config: { band: '5g' }, interfaces: [{ section: 'default_radio1', ifname: 'phy1-ap0' }, { section: 'wwan', ifname: 'phy1-sta0' }] },
};

test('wwan band: the station, its radio and the radios', () => {
	eq(W.wwan_iface(WSTATUS), { radio: 'radio1', ifname: 'phy1-sta0' });
	eq(W.wwan_iface({}), null);
	eq(W.wwan_iface(null), null);

	const radios = [
		{ radio: 'radio0', band: '2g', ap: ['Orbo'], channel: 1 },
		{ radio: 'radio1', band: '5g', ap: ['Orbo-5G'] },
	];
	const info = { ssid: 'Livebox-26E0', bssid: 'a4:3e:51:00:26:e1', channel: 44, signal: -58, quality: 52, quality_max: 70 };

	eq(W.wwan_link(wireless_rbr350('radio1'), WSTATUS, info, 'aa:bb:cc:dd:ee:01\n'), {
		connected: true, radios, radio: 'radio1', band: '5g', bssid: 'A4:3E:51:00:26:E1', ssid: 'Livebox-26E0',
		channel: 44, signal: -58, quality: 74, macaddr: 'AA:BB:CC:DD:EE:01',
	});
	// Not associated: no live link.
	eq(W.wwan_link(wireless_rbr350('radio1'), WSTATUS, { bssid: '00:00:00:00:00:00', signal: 0 }, null), {
		connected: false, radios, radio: 'radio1', band: '5g',
	});
	// Staged on the other radio, netifd still has it on radio1: not this link.
	eq(W.wwan_link(wireless_rbr350('radio0'), WSTATUS, info, null).connected, false);
	// No Wi-Fi uplink: only the radios.
	const w = wireless_rbr350('radio0');

	delete w.wwan;
	eq(W.wwan_link(w, WSTATUS, null, null), { connected: false, radios });
	eq(W.wwan_link(null, null, null, null), { connected: false, radios: [] });
});

test('scan encryption and bands', () => {
	eq(W.encryption_of({ enabled: true, wep: ['open'] }), 'wep');
	eq(W.encryption_of({ enabled: true, wpa: [3], authentication: ['sae'] }), 'sae');
	eq(W.encryption_of({ enabled: true, wpa: [2], authentication: ['802.1x'] }), 'wpa2-eap');
	eq(W.encryption_of({ enabled: true, wpa: [1], authentication: ['psk'] }), 'psk2');
	eq(W.encryption_of(null), 'none');
	eq(W.band_of({ band: 6 }), '6g');
	eq(W.band_of({ channel: 149 }), '5g');
	eq(W.band_of({ channel: 3 }), '2g');
	eq(W.quality_of({ signal: -40 }), 100);
	eq(W.quality_of({ signal: -75 }), 50);
});

/* ── bridge mode (#232) ─────────────────────────────────────────────── */

/** A repeater: the stock router joined to a Wi-Fi as its only uplink, with dhcp. */
function repeater() {
	const cfg = apply_ops(stock(), W.internet_plan_ops(stock(), { mode: 'wwan', uplinks: [], wwan: WWAN }, {}));

	cfg.dhcp = {
		cfg01: sec('dnsmasq', 'cfg01', 0, {}),
		lan: sec('dhcp', 'lan', 1, { interface: 'lan', start: '100', limit: '150', leasetime: '12h', dhcpv4: 'server', dhcpv6: 'server', ra: 'server' }),
	};
	return cfg;
}

test('bridge on: relay interface, fallback LAN address, DHCP off, open wwan zone, mwan3 off, saved settings', () => {
	const cfg = repeater();
	const b = W.builder(cfg);

	W.bridge_ops(b, true, { fallback: { address: '192.168.254.1', mask: 24 } });

	const ops = b.ops();

	stageable(cfg, ops);
	eq(find_op(ops, 'network', 'relay'), { op: 'add', config: 'network', type: 'interface', name: 'relay', values: {
		proto: 'relay', network: ['lan', 'wwan'], forward_dhcp: '1', forward_bcast: '1',
	} });
	eq(find_op(ops, 'network', 'lan')?.values, { ipaddr: '192.168.254.1/24' });
	eq(find_op(ops, 'dhcp', 'lan')?.values, { ignore: '1', dhcpv4: 'disabled', dhcpv6: 'disabled', ra: 'disabled', ndp: 'disabled' });
	eq(find_op(ops, 'firewall', 'orbo_wwan')?.values, { input: 'ACCEPT', forward: 'ACCEPT', masq: '', mtu_fix: '' }, 'no NAT');
	eq(find_op(ops, 'firewall', 'orbo_wwan_lan'), { op: 'add', config: 'firewall', type: 'forwarding', name: 'orbo_wwan_lan', values: { src: 'wwan', dest: 'lan' } });
	eq(find_op(ops, 'mwan3', 'wwan')?.values, { enabled: '0' });
	eq(find_op(ops, 'orbo', 'bridge'), { op: 'add', config: 'orbo', type: 'bridge', name: 'bridge', values: {
		lan_ipaddr: '192.168.1.1/24', mwan3_wwan: '1', dhcp_dhcpv4: 'server', dhcp_dhcpv6: 'server', dhcp_ra: 'server',
	} });
	ok(W.is_bridge(apply_ops(cfg, ops)), 'bridged');
	ok(!W.is_bridge(cfg), 'not before');

	// Again on the bridged router: nothing to do.
	const b2 = W.builder(apply_ops(cfg, ops));

	W.bridge_ops(b2, true, { fallback: { address: '192.168.254.1', mask: 24 } });
	eq(b2.ops(), [], 'idempotent');
});

test('bridge off puts back exactly what was there', () => {
	const cfg = repeater();
	const b = W.builder(cfg);

	W.bridge_ops(b, true, { fallback: { address: '10.254.254.1', mask: 24 } });

	const bridged = apply_ops(cfg, b.ops());
	const b2 = W.builder(bridged);

	W.bridge_ops(b2, false, {});

	const ops = b2.ops();

	stageable(bridged, ops);
	eq(find_op(ops, 'network', 'relay'), { op: 'delete', config: 'network', section: 'relay' });
	eq(find_op(ops, 'orbo', 'bridge'), { op: 'delete', config: 'orbo', section: 'bridge' });
	eq(find_op(ops, 'firewall', 'orbo_wwan_lan'), { op: 'delete', config: 'firewall', section: 'orbo_wwan_lan' });

	const back = apply_ops(bridged, ops);

	eq(back.network, cfg.network, 'network');
	eq(back.dhcp, cfg.dhcp, 'dhcp');
	eq(back.firewall, cfg.firewall, 'firewall');
	eq(back.mwan3, cfg.mwan3, 'mwan3');
	eq(back.orbo, cfg.orbo, 'orbo');

	// Not bridged: off changes nothing.
	const b3 = W.builder(cfg);

	W.bridge_ops(b3, false, {});
	eq(b3.ops(), []);
});

test('bridge off without saved settings (relayd set up by hand): stock DHCP, given LAN address', () => {
	const cfg = repeater();

	cfg.network.relay = sec('interface', 'relay', 9, { proto: 'relay', network: ['lan', 'wwan'] });
	cfg.dhcp.lan.ignore = '1';

	const b = W.builder(cfg);

	W.bridge_ops(b, false, { lan: { address: '192.168.8.1', mask: 24 } });

	const ops = b.ops();

	eq(find_op(ops, 'network', 'lan')?.values, { ipaddr: '192.168.8.1/24' });
	eq(find_op(ops, 'dhcp', 'lan')?.values, { ignore: '' });
	eq(find_op(ops, 'network', 'relay')?.op, 'delete');
	eq(find_op(ops, 'orbo', 'bridge'), null);
});

test('bridge checks and fallback address', () => {
	const cfg = repeater();
	const facts = { relayd: true, wired: false, wwan: { address: '192.168.1.37', mask: 24 } };

	eq(W.bridge_errors(cfg, { enabled: true }, facts), null);
	eq(W.bridge_errors(cfg, { enabled: 'yes' }, facts), { enabled: 'bad-value' });
	eq(W.bridge_errors(cfg, { enabled: true }, { ...facts, relayd: false }), { relayd: 'not-found' });
	eq(W.bridge_errors(cfg, { enabled: true }, { ...facts, wired: true }), { wan: 'not-allowed' });
	eq(W.bridge_errors(stock(), { enabled: true }, facts), { wwan: 'not-found' });
	eq(W.bridge_errors(stock(), { enabled: false }, facts), null, 'off needs nothing');
	eq(W.bridge_errors(cfg, { enabled: true, fallback: { address: '192.168.1.200', mask: 24 } }, facts), { 'fallback.address': 'overlap' });
	eq(W.bridge_errors(cfg, { enabled: true, fallback: { address: '192.168.254.0', mask: 24 } }, facts), { 'fallback.address': 'bad-value' });
	eq(W.bridge_errors(cfg, { enabled: true, fallback: { address: '192.168.254.1', mask: 8 } }, facts), { 'fallback.mask': 'out-of-range' });
	eq(W.bridge_errors(cfg, { enabled: true, fallback: 'x' }, facts), { 'fallback.address': 'bad-value', 'fallback.mask': 'out-of-range' });

	eq(W.bridge_fallback(null), { address: '192.168.254.1', mask: 24 });
	eq(W.bridge_fallback({ address: '192.168.1.37', mask: 24 }), { address: '192.168.254.1', mask: 24 });
	eq(W.bridge_fallback({ address: '192.168.254.20', mask: 24 }), { address: '10.254.254.1', mask: 24 });
});

/* ── Wi-Fi uplink link rate (#292) ───────────────────────────────────── */

// rpcd-mod-iwinfo on an RBR350 (OpenWrt SNAPSHOT), phy1-sta0 associated to a Livebox on 5 GHz.
const STA_ASSOC = { results: [{
	mac: 'E4:5D:51:12:34:56', signal: -58, signal_avg: -57, noise: -92, inactive: 10, connected_time: 3612,
	thr: 0, authorized: true, authenticated: true, preamble: 'long', wme: true, mfp: false, tdls: false,
	'mesh llid': 0, 'mesh plid': 0, 'mesh plink': '', 'mesh local PS': '', 'mesh peer PS': '', 'mesh non-peer PS': '',
	rx: { drop_misc: 0, packets: 1834521, bytes: 2210984512, ht: false, vht: true, he: false, eht: false, mhz: 80, rate: 866700, mcs: 9, '40mhz': false, short_gi: true, nss: 2 },
	tx: { failed: 12, retries: 2311, packets: 912345, bytes: 98765432, ht: false, vht: true, he: false, eht: false, mhz: 80, rate: 780000, mcs: 8, '40mhz': false, short_gi: true, nss: 2 },
}] };
const STA_INFO = {
	phy: 'phy1', ssid: 'Livebox-1234', bssid: 'E4:5D:51:12:34:56', country: 'FR', mode: 'Client', channel: 36,
	center_chan1: 42, frequency: 5180, frequency_offset: 0, txpower: 20, quality: 52, quality_max: 70,
	signal: -58, noise: -92, bitrate: 780000,
	encryption: { enabled: true, wpa: [2], authentication: ['psk'], ciphers: ['ccmp'] },
	htmodes: ['HT20', 'HT40', 'VHT20', 'VHT40', 'VHT80'], hwmodes: ['n', 'ac'], hwmode: 'ac', htmode: 'VHT80',
};

test('link_of: the access point entry gives rx (down) and tx (up) rates, signal and band', () => {
	eq(W.link_of(STA_ASSOC, STA_INFO), { down: 866700000, up: 780000000, signal: -58, band: '5g' });
});

test('link_of: the entry of info.bssid when the list has several, else the first', () => {
	const other = { ...STA_ASSOC.results[0], mac: '02:00:00:00:00:01', rx: { rate: 1000 }, tx: { rate: 1000 } };

	eq(W.link_of({ results: [other, STA_ASSOC.results[0]] }, { ...STA_INFO, bssid: 'e4:5d:51:12:34:56' }).down, 866700000);
	eq(W.link_of({ results: [other] }, null), { down: 1000000, up: 1000000, signal: -58 });
});

test('link_of: info.bitrate alone gives the up rate (no assoclist), 2.4 GHz band', () => {
	eq(W.link_of(null, { ...STA_INFO, frequency: 2437, signal: -71, bitrate: 72200 }), { up: 72200000, signal: -71, band: '2g' });
	eq(W.link_of({ results: [] }, { ...STA_INFO, frequency: 5955 }).band, '6g');
});

test('link_of: not associated (no rates) or garbage is null', () => {
	eq(W.link_of(null, null), null);
	eq(W.link_of({ results: [] }, { ...STA_INFO, bitrate: 0 }), null);
	eq(W.link_of({ results: 'x' }, { bitrate: 'x' }), null);
	eq(W.link_of({ results: [{ mac: 'x', rx: { rate: -1 } }, null] }, {}), null);
});

done();
