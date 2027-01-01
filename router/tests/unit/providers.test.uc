// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The Bouygues Telecom and SFR / RED profiles (#425), and going from one provider to another:
// router/lib/orbo/providers.uc and profile.uc, with what wan.uc and wizard.uc do with them. Orange has its own
// tests (orange.test.uc). Logins and MAC addresses are made up.

'use strict';

import { test, eq, ok, done } from 't';
import * as E from 'orbo.profile';
import * as V from 'orbo.providers';
import * as W from 'orbo.wan';
import * as P from 'orbo.ports';
import * as Z from 'orbo.wizard';
import * as L from 'orbo.safeapply';
import * as U from 'orbo.uciops';
import * as F from 'wizardfx';

const MAC = '02:11:22:AA:BB:CC';

function copy(v) {
	return json(sprintf('%J', v));
}

function sec(t, name, i, v) {
	return { '.type': t, '.name': name, '.index': i, '.anonymous': false, ...v };
}

function apply_ops(cfg, ops) {
	const c = copy(cfg);

	if (!length(ops))
		return c;

	eq(L.validate_ops(ops, 'x'), null, 'ops are valid');

	for (let op in ops) {
		const conf = c[op.config] ??= {};

		if (op.op == 'add')
			conf[op.name] = sec(op.type, op.name, length(keys(conf)), op.values);
		else if (op.op == 'set') {
			ok(conf[op.section] != null, `set on ${op.config}.${op.section}, which exists`);

			for (let k, v in op.values)
				if (!length(v))
					delete conf[op.section][k];
				else
					conf[op.section][k] = v;
		}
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

/** Sections without `.index` and in a fixed order: one built in another order compares equal. */
function plain(conf) {
	const out = {};

	for (let name in sort(keys(conf))) {
		const s = out[name] = {};

		for (let k in sort(keys(conf[name])))
			if (k != '.index')
				s[k] = conf[name][k];
	}

	return out;
}

const dhcp = { interface: 'wan', name: 'Fiber', proto: 'dhcp' };
const orange = { ...dhcp, orange: { username: 'fti/abc1234', macaddr: MAC, auth: '00ff' } };
const bouygues = { ...dhcp, bouygues: { macaddr: MAC } };
const sfr = { ...dhcp, sfr: {} };
const free = { ...dhcp, free: { macaddr: MAC } };
const start = () => edit(F.stock_router(), dhcp, 'wan');

test('Bouygues on: VLAN 100, one MAC address everywhere, DHCP at priority 6, IGMP at 5', () => {
	const c = edit(start(), bouygues, 'wan'), n = c.network;

	eq([n.wan.device, n.wan6.device], ['wan.100', 'wan.100']);
	eq([n.orbo_dev_wan.vid, n.orbo_dev_wan.macaddr, n.orbo_dev_wan.egress_qos_mapping], ['100', '02:11:22:aa:bb:cc', ['5:5', '6:6']]);
	eq(n.orbo_dev_wan.igmpversion, '2', 'the TV service only knows IGMPv2');
	eq([n.wan.vendorid, n.wan.clientid, n.wan.sendopts, n.wan.hostname], ['BYGTELIAD', '01021122aabbcc', null, null]);
	eq([n.wan6.proto, n.wan6.clientid, n.wan6.reqaddress, n.wan6.reqprefix, n.wan6.norelease],
		['dhcpv6', '00030001021122aabbcc', 'try', 'auto', '1']);
	eq(V.lines_of(c), { wan: 'wan.100' });

	const r = E.nft_ruleset('bouygues', 'wan', 'wan.100', V.PROFILES.bouygues.priority);

	ok(index(r, 'table netdev orbo_bouygues_wan') == 0 && index(r, 'udp sport 68 udp dport 67 meta priority set 0:6 accept') > 0);
	ok(index(r, 'ip protocol igmp meta priority set 0:5 accept') < index(r, 'meta priority set 0:0\n') && index(r, 'ip protocol igmp') > 0);
	ok(index(r, 'arp') < 0 && index(r, 'dscp') < 0, 'nothing else was published');
});

test('Bouygues on a device section of the user: IGMP version lent and given back', () => {
	const cfg = start();

	cfg.network.mine = sec('device', 'mine', 50, { name: 'wan.100', type: '8021q', ifname: 'wan', vid: '100', igmpversion: '3' });

	const on = edit(cfg, bouygues, 'wan');

	eq([on.network.mine.igmpversion, on.network.mine.orbo_igmpversion, on.network.orbo_dev_wan], ['2', '3', null]);
	eq(plain(edit(on, dhcp, 'wan').network), plain(cfg.network));

	delete cfg.network.mine.igmpversion;
	eq(plain(edit(edit(cfg, bouygues, 'wan'), dhcp, 'wan').network), plain(cfg.network));
});

test('SFR on: untagged, a vendor class that starts with neufbox', () => {
	const c = edit(start(), sfr, 'wan'), n = c.network;

	eq([n.wan.device, n.wan6.device, n.orbo_dev_wan], ['wan', 'wan', null]);
	eq([n.wan.vendorid, n.wan.clientid, n.wan.sendclientid], [V.SFR_VENDOR, null, 'hardware']);
	eq([n.wan6.clientid, n.wan6.sendclientid, n.wan6.reqaddress, n.wan6.vendorclass, n.wan6.sendopts], [null, 'hardware', 'try', null, null]);
	eq(V.lines_of(c), {}, 'no priority rules');

	const m = edit(c, { ...dhcp, sfr: { macaddr: MAC, vendorid: 'neufbox_mine' } }, 'wan').network;

	eq([m.orbo_dev_wan.name, m.orbo_dev_wan.macaddr, m.orbo_dev_wan.egress_qos_mapping], ['wan', '02:11:22:aa:bb:cc', null]);
	eq([m.wan.vendorid, m.wan.clientid, m.wan.sendclientid, m.wan6.clientid, m.wan6.sendclientid],
		['neufbox_mine', '01021122aabbcc', null, '00030001021122aabbcc', null]);
	eq(plain(edit(edit(c, { ...dhcp, sfr: { macaddr: MAC } }, 'wan'), sfr, 'wan').network), plain(n), 'the MAC address can be taken away');
});

test('from any provider to any other: the same as starting with it, and plain DHCP gets its own back', () => {
	const before = start();

	before.network.wan.hostname = 'my-router';
	before.network.wan.reqopts = '42';
	before.network.wan6.reqprefix = '60';
	before.network.wan6.disabled = '1';

	const no6 = start();

	delete no6.network.wan6;

	for (let name, s in no6.firewall)
		if (s.name == 'wan')
			s.network = ['wan'];

	const alias = start();

	alias.network.wan6.device = '@wan';

	const full = { ...dhcp, free: { macaddr: MAC, address: '203.0.113.77', large: true } };
	const all = { orange, bouygues, sfr, free, full, own: { ...dhcp, sfr: { macaddr: MAC, vendorid: 'neufbox_mine' } } };

	for (let what, cfg in { before, no6, alias })
		for (let a, first in all)
			for (let b, second in all) {
				const on = edit(edit(cfg, first, 'wan'), second, 'wan'), direct = edit(cfg, second, 'wan');

				for (let conf in ['network', 'orbo', 'firewall'])
					eq(plain(on[conf]), plain(direct[conf]), `${what}: ${a} then ${b}, ${conf}`);

				eq(edit(on, second, 'wan'), on, `${what}: ${b} twice is once`);

				const off = edit(on, dhcp, 'wan');

				for (let conf in ['network', 'orbo', 'firewall'])
					eq(plain(off[conf]), plain(cfg[conf]), `${what}: ${a}, ${b}, DHCP, ${conf}`);
			}
});

test('leaving Orange for another provider leaves neither login nor value', () => {
	const c = edit(edit(start(), orange, 'wan'), sfr, 'wan');

	ok(index(sprintf('%J', c), '00ff') < 0 && index(sprintf('%J', c), 'fti/') < 0);

	const errs = W.uplink_errors({ ...dhcp, orange: { username: 'fti/abc1234', macaddr: MAC } }, { cfg: c });

	eq(errs, [['orange.password', 'required']], 'coming back asks for the password');
});

test('checks', () => {
	const cfg = start();
	const bad = (o, c, egress) => {
		const out = {};

		for (let x in W.uplink_errors({ ...dhcp, ...o }, { cfg: c ?? cfg, egress: egress ?? (() => true) }))
			out[x[0]] = x[1];

		return out;
	};
	const old = copy(cfg);

	old.network.sw = sec('switch_vlan', 'sw', 40, { vlan: '2' });

	eq(bad({ bouygues: { macaddr: MAC } }), {});
	eq(bad({ bouygues: {} }), { 'bouygues.macaddr': 'required' });
	eq(bad({ bouygues: { macaddr: '01:00:00:00:00:01' } }), { 'bouygues.macaddr': 'bad-value' });
	eq(bad({ bouygues: 'x' }), { bouygues: 'bad-value' });
	eq(bad({ bouygues: { macaddr: MAC } }, null, () => false), { proto: 'not-supported' });
	eq(bad({ bouygues: { macaddr: MAC } }, old), { proto: 'not-supported' });
	eq(bad({ sfr: {} }, old, () => false), {}, 'SFR needs neither a VLAN nor priorities');
	eq(bad({ sfr: { macaddr: '', vendorid: '' } }), {});
	eq(bad({ sfr: { macaddr: 'x', vendorid: 'neufbox_NB6VAC-MAIN-R4.0.47h3' } }), { 'sfr.macaddr': 'bad-value' });
	eq(bad({ sfr: 1 }), { sfr: 'bad-value' });

	for (let v in ['box', 'Neufbox', 'neufbox_a b', "neufbox'", 'neufbox\n', 5])
		eq(bad({ sfr: { vendorid: v } }), { 'sfr.vendorid': 'bad-value' }, `${v}`);

	let long = 'neufbox';

	while (length(long) < 129)
		long += 'x';

	eq(bad({ sfr: { vendorid: long } }), { 'sfr.vendorid': 'too-long' });
});

test('wizard: the plan reads them back, and staging it changes nothing', () => {
	for (let u in [bouygues, sfr, { ...dhcp, sfr: { macaddr: MAC, vendorid: 'neufbox_mine' } }, free,
		{ ...dhcp, free: { macaddr: MAC, address: '203.0.113.77', large: true } }]) {
		const on = edit(start(), u, 'wan'), back = Z.defaults_of(on, F.ROUTER_PORTS, {}).internet.uplinks[0];
		const name = V.wanted(u), want = { ...u[name] };

		if (want.macaddr)
			want.macaddr = lc(want.macaddr);

		eq(back, { interface: 'wan', proto: 'dhcp', name: 'Fiber', [name]: want });
		eq(edit(on, back, 'wan'), on);
	}
});

test('port roles: the line moves with its port', () => {
	const ports = F.ROUTER_PORTS;

	for (let u in [bouygues, { ...dhcp, sfr: { macaddr: MAC } }]) {
		const on = edit(start(), u, 'wan'), roles = P.roles_of(ports, on.network);
		const moved = apply_ops(on, P.role_ops(ports, on, { ...roles, wan: 'lan', lan1: 'wan' })).network;
		const dev = u.bouygues ? 'lan1.100' : 'lan1';

		eq([moved.wan.device, moved.wan6.device, moved.orbo_dev_wan.name, moved.orbo_dev_wan.macaddr], [dev, dev, dev, '02:11:22:aa:bb:cc']);
		eq(moved.orbo_dev_wan.igmpversion, u.bouygues ? '2' : null);
	}
});

test('status: the provider, and no refusal guessed from a private address', () => {
	for (let u in [bouygues, sfr]) {
		const st = W.overview(edit(start(), u, 'wan'), { interface: [{ interface: 'wan', up: true,
			'ipv4-address': [{ address: '10.12.0.3', mask: 31 }], route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.12.0.2' }] }] }, {}, [], [], {}).uplinks[0];

		eq([st.provider, st.refused, st.ipv4], [V.wanted(u), null, { address: '10.12.0.3', mask: 31, gateway: '10.12.0.2' }]);
	}
});

done();
