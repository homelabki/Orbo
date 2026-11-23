// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Fixtures for the wizard unit tests: UCI snapshots of a stock OpenWrt 25.12 DSA router and of the
// QEMU armsr image, the demo plans of docs/api.md, and a small in-memory `uci` that applies change ops.

'use strict';

function clone(v) {
	return json(sprintf('%J', v));
}

/** Snapshot from { config: [[name, type, values, anonymous?], …] } (adds .name/.type/.index). */
function conf(spec) {
	const out = {};

	for (let config, list in spec) {
		out[config] = {};

		for (let i = 0; i < length(list); i++) {
			const e = list[i];

			out[config][e[0]] = { '.name': e[0], '.type': e[1], '.index': i, '.anonymous': !!e[3], ...clone(e[2] ?? {}) };
		}
	}

	return out;
}

const COMMON = {
	dhcp: [
		['cfg01411c', 'dnsmasq', { domainneeded: '1', localise_queries: '1', rebind_protection: '1', local: '/lan/', domain: 'lan', expandhosts: '1', authoritative: '1', readethers: '1', leasefile: '/tmp/dhcp.leases', localservice: '1' }, true],
		['lan', 'dhcp', { interface: 'lan', start: '100', limit: '150', leasetime: '12h', dhcpv4: 'server' }],
		['wan', 'dhcp', { interface: 'wan', ignore: '1' }],
	],
	firewall: [
		['cfg01e63d', 'defaults', { syn_flood: '1', input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' }, true],
		['cfg02dc81', 'zone', { name: 'lan', network: ['lan'], input: 'ACCEPT', output: 'ACCEPT', forward: 'ACCEPT' }, true],
		['cfg03dc81', 'zone', { name: 'wan', network: ['wan', 'wan6'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' }, true],
		['cfg04ad58', 'forwarding', { src: 'lan', dest: 'wan' }, true],
		['cfg0592bd', 'rule', { name: 'Allow-DHCP-Renew', src: 'wan', proto: 'udp', dest_port: '68', target: 'ACCEPT', family: 'ipv4' }, true],
	],
	mwan3: [
		['globals', 'globals', { mmx_mask: '0x3F00' }],
		['wan', 'interface', { enabled: '1', initial_state: 'online', family: 'ipv4', track_ip: ['1.0.0.1', '1.1.1.1', '208.67.222.222', '208.67.220.220'], track_method: 'ping', reliability: '2', count: '1', size: '56', max_ttl: '60', timeout: '4', interval: '10', failure_interval: '5', recovery_interval: '5', down: '5', up: '5' }],
		['wan2', 'interface', { enabled: '0', initial_state: 'online', family: 'ipv4', track_ip: ['1.0.0.1', '1.1.1.1'], reliability: '1', interval: '10', down: '5', up: '5' }],
		['wan_m1_w3', 'member', { interface: 'wan', metric: '1', weight: '3' }],
		['wan2_m1_w2', 'member', { interface: 'wan2', metric: '1', weight: '2' }],
		['balanced', 'policy', { use_member: ['wan_m1_w3', 'wan2_m1_w2'] }],
		['default_rule_v4', 'rule', { dest_ip: '0.0.0.0/0', use_policy: 'balanced', family: 'ipv4' }],
	],
	system: [
		['cfg01e48a', 'system', { hostname: 'OpenWrt', timezone: 'UTC', zonename: 'UTC', ttylogin: '0', log_size: '128', urandom_seed: '0' }, true],
		['ntp', 'timeserver', { enabled: '1', enable_server: '0', server: ['0.openwrt.pool.ntp.org'] }],
	],
	orbo: [
		['main', 'orbo', { force_https: '0' }],
	],
};

/** A stock DSA router: ports wan, lan1–lan4 in br-lan, two radios (disabled), stock Wi-Fi. */
function stock_router() {
	return conf({
		network: [
			['loopback', 'interface', { device: 'lo', proto: 'static', ipaddr: '127.0.0.1', netmask: '255.0.0.0' }],
			['globals', 'globals', { ula_prefix: 'fd12:3456:789a::/48' }],
			['cfg030f15', 'device', { name: 'br-lan', type: 'bridge', ports: ['lan1', 'lan2', 'lan3', 'lan4'] }, true],
			['lan', 'interface', { device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0', ip6assign: '60' }],
			['wan', 'interface', { device: 'wan', proto: 'dhcp' }],
			['wan6', 'interface', { device: 'wan', proto: 'dhcpv6' }],
		],
		wireless: [
			['radio0', 'wifi-device', { type: 'mac80211', path: 'platform/soc/18000000.wifi', band: '2g', channel: '1', htmode: 'HE20', disabled: '1' }],
			['default_radio0', 'wifi-iface', { device: 'radio0', network: 'lan', mode: 'ap', ssid: 'OpenWrt', encryption: 'none' }],
			['radio1', 'wifi-device', { type: 'mac80211', path: 'platform/soc/18000000.wifi+1', band: '5g', channel: '36', htmode: 'HE80', disabled: '1' }],
			['default_radio1', 'wifi-iface', { device: 'radio1', network: 'lan', mode: 'ap', ssid: 'OpenWrt', encryption: 'none' }],
		],
		usteer: [
			['cfg01fbc2', 'usteer', { network: 'lan', syslog: '1', ipv6: '0', local_mode: '0' }, true],
		],
		...COMMON,
	});
}

const ROUTER_PORTS = [
	{ device: 'wan', label: 'WAN', index: 0, suggested: 'wan' },
	{ device: 'lan1', label: 'LAN 1', index: 1, suggested: 'lan' },
	{ device: 'lan2', label: 'LAN 2', index: 2, suggested: 'lan' },
	{ device: 'lan3', label: 'LAN 3', index: 3, suggested: 'lan' },
	{ device: 'lan4', label: 'LAN 4', index: 4, suggested: 'lan' },
];

const ROUTER_BOARD = { network: { lan: { ports: ['lan1', 'lan2', 'lan3', 'lan4'], protocol: 'static' }, wan: { device: 'wan', protocol: 'dhcp' } } };

/**
 * The QEMU armsr/armv8 image: lan on eth0, wan on eth1, no Wi-Fi. config_generate always bridges
 * lan (`br-lan` with the one port); `bridged: false` is a board config without that bridge.
 */
function qemu(bridged) {
	const lan = bridged === false
		? [['lan', 'interface', { device: 'eth0', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0', ip6assign: '60' }]]
		: [['cfg030f15', 'device', { name: 'br-lan', type: 'bridge', ports: ['eth0'] }, true],
			['lan', 'interface', { device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0', ip6assign: '60' }]];

	return conf({
		network: [
			['loopback', 'interface', { device: 'lo', proto: 'static', ipaddr: '127.0.0.1', netmask: '255.0.0.0' }],
			['globals', 'globals', { ula_prefix: 'fd12:3456:789a::/48' }],
			...lan,
			['wan', 'interface', { device: 'eth1', proto: 'dhcp' }],
			['wan6', 'interface', { device: 'eth1', proto: 'dhcpv6' }],
		],
		wireless: [],
		...COMMON,
	});
}

const QEMU_PORTS = [{ device: 'eth1', label: 'eth1', index: 0, suggested: 'wan' }, { device: 'eth0', label: 'eth0', index: 1, suggested: 'lan' }];

const ZONES = [['America/New_York', 'EST5EDT,M3.2.0,M11.1.0'], ['Europe/Paris', 'CET-1CEST,M3.5.0,M10.5.0/3'], ['UTC', 'UTC0']];

const KEY = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOrbo0rbo0rbo0rbo0rbo0rbo0rbo0rbo0rbo0rbo0rb nico@laptop';

/** Single WAN on the stock router: new LAN, one Wi-Fi on both bands, a guest Wi-Fi, port lan4 for IoT. */
function router_plan() {
	return {
		admin: { password: 'copper-lantern-river-42', ssh: { key_only: false, keys: [KEY] } },
		ports: { roles: { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'iot' } },
		internet: { mode: 'single', uplinks: [{ interface: 'wan', name: 'Fiber', proto: 'dhcp' }] },
		lan: {
			address: '192.168.1.1', mask: 24,
			dhcp: { start: '192.168.1.100', end: '192.168.1.250', leasetime: 12 },
			domain: 'home.lan',
			dns: { mode: 'provider' },
		},
		wifi: {
			country: 'FR',
			networks: [
				{ network: 'lan', enabled: true, ssid: 'Orbo-Home', key: 'maple-harbor-7319', encryption: 'sae-mixed', bands: ['2g', '5g'] },
				{ network: 'guest', enabled: true, ssid: 'Orbo-Guest', key: 'sunny-guest-2026', encryption: 'sae-mixed', bands: ['2g'] },
			],
		},
		system: { hostname: 'orbo-home', zonename: 'Europe/Paris', update_check: false, theme: 'system' },
		mesh: { mode: 'router' },
	};
}

/** Dual WAN on the stock router: lan1 is the second uplink (PPPoE on VLAN 835), failover, lan3 off. */
function dual_plan() {
	const p = router_plan();

	p.ports.roles = { wan: 'wan', lan1: 'wan2', lan2: 'lan', lan3: 'off', lan4: 'guest' };
	p.internet = {
		mode: 'dual',
		uplinks: [
			{ interface: 'wan', name: 'Fiber', proto: 'dhcp' },
			{ interface: 'wan2', name: 'Cable', proto: 'pppoe', pppoe: { username: 'u@isp', password: 'secret', vlan: 835 } },
		],
		dual: {
			policy: 'failover',
			members: [{ interface: 'wan', metric: 1, weight: 3 }, { interface: 'wan2', metric: 2, weight: 1 }],
			track_ip: ['1.1.1.1', '9.9.9.9'],
			interval: 5,
			down: 3,
		},
	};
	p.lan.address = '10.0.0.1';
	p.lan.mask = 24;
	p.lan.dhcp = { start: '10.0.0.100', end: '10.0.0.199', leasetime: 24 };
	p.lan.dns = { mode: 'custom', servers: ['9.9.9.9'] };
	p.wifi.networks[1].bands = ['2g', '5g'];

	return p;
}

/** Mesh node joining "orbo-mesh" over Wi-Fi. */
function node_plan() {
	return {
		admin: { password: 'copper-lantern-river-42', ssh: { key_only: false, keys: [] } },
		system: { hostname: 'upstairs', zonename: 'Europe/Paris', update_check: false, theme: 'system' },
		mesh: { mode: 'node', mesh_id: 'orbo-mesh', ticket: 'tk-482913', backhaul: 'wireless' },
	};
}

const TICKET = {
	mesh_id: 'orbo-mesh', ticket: 'tk-482913', expires: 1795350600, mesh_key: 'mesh-secret-1234',
	main: { hostname: 'orbo-home', address: '192.168.1.1' },
	wifi: {
		country: 'FR',
		networks: [{ network: 'lan', enabled: true, ssid: 'Orbo-Home', key: 'maple-harbor-7319', encryption: 'sae-mixed', bands: ['2g', '5g'] }],
		roaming: {
			usteer: { network: 'lan', syslog: '1', min_snr: '20', roam_scan_snr: '-65' },
			ap: { ieee80211r: '1', mobility_domain: '4f57', ft_over_ds: '0', ieee80211k: '1', ieee80211v: '1', bss_transition: '1' },
		},
		mesh: { band: '5g', channel: '44', htmode: 'HE80' },
	},
};

function ctx_of(cfg, ports, extra) {
	return { cfg, ports, password_set: true, zones: ZONES, request_port: null, modems: [], doh: true, ticket: TICKET, now: 1795350000, ui_port: 8888, ...(extra ?? {}) };
}

/** Applies change ops to a snapshot, as rpcd's uci would (empty value = delete). */
function apply_ops(cfg, ops) {
	const out = clone(cfg);
	let n = 0;

	const put = (s, values) => {
		for (let o, v in values ?? {}) {
			if (v == null || (type(v) == 'string' && !length(v)) || (type(v) == 'array' && !length(v)))
				delete s[o];
			else
				s[o] = clone(v);
		}
	};

	for (let op in ops) {
		const c = out[op.config] ??= {};

		switch (op.op) {
		case 'set':
			if (!c[op.section])
				die(`set on missing ${op.config}.${op.section}`);

			put(c[op.section], op.values);
			break;

		case 'add': {
			const name = op.name ?? sprintf('cfgnew%02d', n++);

			if (c[name])
				die(`add of existing ${op.config}.${name}`);

			c[name] = { '.name': name, '.type': op.type, '.index': 1000 + n++, '.anonymous': op.name == null };
			put(c[name], op.values);
			break;
		}

		case 'delete':
			if (!c[op.section])
				die(`delete of missing ${op.config}.${op.section}`);

			if (op.options)
				for (let o in op.options)
					delete c[op.section][o];
			else
				delete c[op.section];

			break;
		}
	}

	return out;
}

/** Ops as "op config.section" lines, with values, for readable assertions. */
function find_op(ops, op, config, section) {
	for (let o in ops)
		if (o.op == op && o.config == config && (o.section ?? o.name) == section)
			return o;

	return null;
}

export {
	clone, conf, stock_router, qemu, ROUTER_PORTS, ROUTER_BOARD, QEMU_PORTS, ZONES, KEY,
	router_plan, dual_plan, node_plan, TICKET, ctx_of, apply_ops, find_op
};
