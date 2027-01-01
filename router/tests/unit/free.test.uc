// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The Free profile (#425): router/lib/orbo/free.uc and what the modules that look at uplinks make of a section that
// netifd must not see. Addresses and MAC addresses are made up.

'use strict';

import { test, eq, ok, done } from 't';
import * as F from 'orbo.free';
import * as V from 'orbo.providers';
import * as W from 'orbo.wan';
import * as P from 'orbo.ports';
import * as K from 'orbo.packages';
import * as T from 'orbo.traffic';
import * as Q from 'orbo.pubip';
import * as L from 'orbo.safeapply';
import * as U from 'orbo.uciops';
import * as X from 'wizardfx';

const MAC = '02:11:22:AA:BB:CC';
const dhcp = { interface: 'wan', name: 'Fiber', proto: 'dhcp' };
const free = { ...dhcp, free: { macaddr: MAC } };
const RULE = 'type=map-e,ealen=10,prefix4len=24,prefix6len=50,ipv4prefix=203.0.113.0,ipv6prefix=2001:db8:dd00::,psidlen=2,br=2001:db8:ffff::1, ';
const LINE = { up: true, prefix: { address: '2001:db8:dd00:50::', mask: 60 }, rule: RULE, mtu: 1500 };

function apply_ops(cfg, ops) {
	const c = json(sprintf('%J', cfg));

	if (length(ops))
		eq(L.validate_ops(ops, 'x'), null, 'ops are valid');

	for (let op in ops) {
		const conf = c[op.config] ??= {};

		if (op.op == 'add')
			conf[op.name] = { '.type': op.type, '.name': op.name, '.index': length(keys(conf)), '.anonymous': false, ...op.values };
		else if (op.op == 'set')
			for (let k, v in op.values)
				if (!length(v))
					delete conf[op.section][k];
				else
					conf[op.section][k] = v;
		else if (op.options)
			for (let k in op.options)
				delete conf[op.section][k];
		else
			delete conf[op.section];
	}

	return c;
}

function edit(cfg, u, port) {
	const b = U.builder(cfg);

	W.uplink_ops(b, u, port);
	return apply_ops(cfg, b.ops());
}

const start = () => edit(X.stock_router(), dhcp, 'wan');

test('on: VLAN 836, DHCPv6 only, and a name left to the tunnel', () => {
	const c = edit(start(), free, 'wan'), n = c.network;

	eq([n.wan.device, n.wan.disabled, n.wan.orbo_tunnel, n.wan.metric], ['wan.836', '1', '1', '10']);
	eq([n.wan6.device, n.wan6.proto, n.wan6.iface_map, n.wan6.clientid, n.wan6.reqprefix, n.wan6.disabled],
		['wan.836', 'dhcpv6', '0', '00030001021122aabbcc', 'auto', null]);
	eq([n.orbo_dev_wan.vid, n.orbo_dev_wan.macaddr, n.orbo_dev_wan.egress_qos_mapping], ['836', '02:11:22:aa:bb:cc', null]);
	eq([c.firewall.orbo_tunnel_wan.proto, c.firewall.orbo_tunnel_wan.src, c.firewall.orbo_tunnel_wan.family], ['4', 'wan', 'ipv6']);
	eq(V.lines_of(c), {}, 'no priority rules');
	eq(F.settings(c, 'wan'), { address: null, large: false, metric: '10' });
	eq(F.settings(start(), 'wan'), null);

	const off = edit(c, dhcp, 'wan');

	eq([off.network.wan.disabled, off.network.wan.orbo_tunnel, off.network.wan6.iface_map, off.firewall.orbo_tunnel_wan], [null, null, null, null]);
});

test('checks', () => {
	const bad = (o, has) => {
		const out = {};

		for (let x in W.uplink_errors({ ...dhcp, free: o }, { cfg: start(), egress: () => false, has }))
			out[x[0]] = x[1];

		return out;
	};

	eq(bad({ macaddr: MAC }), {}, 'no priorities: any kernel');
	eq(bad({}), { 'free.macaddr': 'required' });
	eq(bad({ macaddr: '01:00:00:00:00:01' }), { 'free.macaddr': 'bad-value' });
	eq(bad('x', () => true), { free: 'bad-value' });
	eq(bad({ macaddr: MAC, address: '', large: true }), {});
	eq(bad({ macaddr: MAC, large: 1 }), { 'free.large': 'bad-value' });

	for (let a in ['192.168.1.1', '10.0.0.1', '100.64.0.1', '0.0.0.0', '224.0.0.1', '8.8.8', '2001:db8::1', 5])
		eq(bad({ macaddr: MAC, address: a }), { 'free.address': 'bad-value' }, `${a}`);

	eq(bad({ macaddr: MAC }, (id) => id != 'map'), { 'free.package': 'not-installed' });
	eq(bad({ macaddr: MAC, address: '203.0.113.77' }, (id) => id != 'map'), {}, 'a full address needs the other package');
	eq(bad({ macaddr: MAC, address: '203.0.113.77' }, (id) => id != 'dslite'), { 'free.package': 'not-installed' });
});

test('the tunnel: shared', () => {
	const o = { large: false, metric: '10' };
	const r = F.tunnel('wan', o, LINE).interfaces;

	const names = (up) => [`${up}6`, `${up}6_`, `${up}_`];

	eq(length(r), 2);
	eq(r[1], { name: 'wan6_', proto: 'none' });
	// netifd's order: never the line's interface right before the one that sits on it.
	eq(sort(names('wan')), names('wan'));
	eq(sort(names('wan2')), names('wan2'));
	eq([r[0].name, r[0].proto, r[0].tunlink, r[0].rule, r[0].mtu, r[0].metric], ['wan', 'map', 'wan6', trim(RULE), 1460, 10]);
	ok(sprintf('%J', r) != sprintf('%J', F.tunnel('wan', o, { ...LINE, prefix: { address: '2001:db8:dd00:90::', mask: 60 } }).interfaces),
		'another prefix is another tunnel');
	eq(F.tunnel('wan', o, { ...LINE, up: false }), { problem: 'waiting' });
	eq(F.tunnel('wan', o, { ...LINE, prefix: null }), { problem: 'no-prefix' });
	eq(F.tunnel('wan', o, { ...LINE, rule: '' }), { problem: 'no-rule' });
	eq(F.tunnel('wan', o, { ...LINE, rule: null }), { problem: 'no-rule' });
});

test('the tunnel: a full address', () => {
	const o = { address: '203.0.113.77', large: true, metric: '20' };
	const r = F.tunnel('wan2', o, { ...LINE, mtu: 1540 }).interfaces;

	eq([r[0].proto, r[0].ip4ifaddr, r[0].peeraddr, r[0].mtu, r[0].tunlink], ['ipip6', '203.0.113.77', '2001:db8:ffff::1', 1500, 'wan26']);
	eq(r[0].ip6addr, '2001:db8:dd00:50:0:ffff:ffff:0');
	eq(r[1], { name: 'wan2_', ifname: '@wan26', proto: 'static', ip6addr: ['2001:db8:dd00:50:0:ffff:ffff:0'] });
	eq(r[2], { name: 'wan26_', proto: 'none' });
	eq(F.tunnel('wan', o, { ...LINE, rule: '' }).interfaces[0].peeraddr, F.RELAY, 'the line does not name its relay');
	eq(F.relay_of('type=map-e,br=nonsense,'), null);
});

test('the prefix in use: not one that the line withdrew', () => {
	const old = { address: '2001:db8:dd00:50::', preferred: 0, valid: 60 }, now = { address: '2001:db8:dd00:a0::', preferred: 600, valid: 900 };
	const forever = { address: '2001:db8:dd00:a0::' };

	eq(F.prefix_of([old, now], true), now);
	eq(F.prefix_of([old, forever], true), forever);
	eq(F.prefix_of([old], true), old, 'the only one');
	eq(F.prefix_of([], true), null);
	eq(F.prefix_of(null, false), null);
	eq(F.prefix_of([old, now], false), old, 'shared: the one that mapcalc takes');
});

test('packet size: never more than the line carries', () => {
	eq(map([1500, 1540, 1700, 1492, 1280], (n) => F.inner_mtu(n, true)), [1460, 1500, 1500, 1452, 1280]);
	eq(map([1500, 1540, 1492], (n) => F.inner_mtu(n, false)), [1460, 1460, 1452]);
});

const FIREWALL = [];

for (let p in ['icmp', 'tcp', 'udp'])
	push(FIREWALL, { type: 'nat', target: 'SNAT', proto: p, snat_ip: '203.0.113.9', snat_port: '16384-32767' });

const DUMP = { interface: [
	{ interface: 'lan', up: true, l3_device: 'br-lan', proto: 'static' },
	{ interface: 'wan', up: true, uptime: 7, l3_device: 'map-wan', proto: 'map', dynamic: true, 'ipv4-address': [{ address: '203.0.113.9', mask: 32 }],
		route: [{ target: '0.0.0.0', mask: 0, nexthop: '0.0.0.0' }], 'dns-server': [], data: { firewall: FIREWALL } },
	{ interface: 'wan6', up: true, l3_device: 'wan.836', proto: 'dhcpv6', 'ipv6-prefix': [{ address: '2001:db8:dd00:50::', mask: 60 }],
		route: [{ target: '::', mask: 0, nexthop: 'fe80::1' }], 'dns-server': ['2001:db8::53'] },
	{ interface: 'wan_', up: true, l3_device: 'wan.836', proto: 'static' },
] };

test('status: an uplink like the others, with its ports', () => {
	const c = edit(start(), free, 'wan');
	const st = (dump, seen) => W.overview(c, dump, {}, [], [], { wan: { free: seen } }).uplinks[0];
	const s = st(DUMP, { mtu: 1460, package: true });

	eq([s.interface, s.up, s.uptime, s.provider, s.device, s.port, s.ipv4], ['wan', true, 7, 'free', 'wan.836', 'wan', { address: '203.0.113.9', mask: 32 }]);
	eq(s.tunnel, { shared: true, state: 'up', mtu: 1460, ports: [[16384, 32767]] });
	eq(s.dns, ['2001:db8::53'], 'the line\'s DNS servers');
	eq(s.ipv6_prefix, { address: '2001:db8:dd00:50::', mask: 60 });

	const none = { interface: [DUMP.interface[0], DUMP.interface[2]] };

	eq(st(none, { package: true, rule: '' }).tunnel, { shared: true, state: 'no-rule' });
	eq(st(none, { package: true, rule: RULE }).tunnel, { shared: true, state: 'waiting' });
	eq(st(none, { package: false }).tunnel, { shared: true, state: 'no-package' });
	eq(st({ interface: [] }, null).tunnel, { shared: true, state: 'waiting' });
	eq(st({ interface: [] }, null).up, false);
});

test('pings of a shared address stay in its ports', () => {
	const s = F.shared_of(DUMP.interface[1]);

	eq(s, { address: '203.0.113.9', ports: [[16384, 32767]] });
	ok(index(F.nft_ruleset('wan', 'map-wan', s), 'oifname "map-wan" ip protocol icmp snat ip to 203.0.113.9:16384-32767') > 0);
	eq(F.shared_of({ data: { firewall: [{ type: 'nat', target: 'SNAT', snat_ip: '203.0.113.9' }] } }), null, 'a whole address');
	eq(F.shared_of(null), null);
});

test('traffic: the line is counted once, under the uplink\'s name', () => {
	eq(T.pick_interfaces(DUMP), { lan: { dev: 'br-lan', role: 'lan' }, wan: { dev: 'wan.836', role: 'wan' } });

	// OpenWrt's own name for it, set up by hand.
	const by_hand = { interface: [DUMP.interface[2], { ...DUMP.interface[1], interface: 'wan6_4' }] };

	eq(T.pick_interfaces(by_hand), { wan6: { dev: 'wan.836', role: 'wan' } });
});

test('public address: over the tunnel, IPv6 over the line', () => {
	const l = Q.line_of(DUMP, 'wan');

	eq([l.ipv4, l.ipv6.device], [{ device: 'map-wan', address: '203.0.113.9' }, 'wan.836']);
});

test('port roles: the line keeps its port, loses it, and gets it back', () => {
	const ports = X.ROUTER_PORTS, on = edit(start(), free, 'wan'), roles = P.roles_of(ports, on.network);
	const move = (c, r) => apply_ops(c, P.role_ops(ports, c, r));

	eq(roles.wan, 'wan');
	ok(P.wired_uplink(ports, on.network, roles));

	const moved = move(on, { ...roles, wan: 'lan', lan1: 'wan' }).network;

	eq([moved.wan.device, moved.wan6.device, moved.orbo_dev_wan.name, moved.wan.disabled, moved.wan.orbo_tunnel],
		['lan1.836', 'lan1.836', 'lan1.836', '1', '1']);

	const gone = move(on, { ...roles, wan: 'lan' });

	eq([gone.network.wan.disabled, gone.network.wan.orbo_tunnel, gone.network.wan6.device], ['1', '0', '@wan']);
	eq([P.roles_of(ports, gone.network).wan, F.settings(gone, 'wan'), W.overview(gone, DUMP, {}, [], [], {}).uplinks], ['lan', null, []]);

	const back = move(gone, roles).network;

	eq([back.wan.disabled, back.wan.orbo_tunnel, back.wan.device, back.wan6.device], ['1', '1', 'wan.836', 'wan.836']);
});

test('packages: what the tunnel needs comes back after an upgrade', () => {
	const c = edit(start(), free, 'wan'), f = edit(start(), { ...dhcp, free: { macaddr: MAC, address: '203.0.113.77' } }, 'wan');

	ok('map' in K.features_in_use(c) && !('dslite' in K.features_in_use(c)));
	ok('dslite' in K.features_in_use(f) && !('map' in K.features_in_use(f)));
	eq(K.want_of({ features: ['map', 'dslite', 'relayd'] }).features, ['map', 'dslite']);
	eq(K.packages_of(['map', 'dslite']), ['map', 'ds-lite']);
});

done();
