// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The Orange profile and the VLAN / MAC address of DHCP uplinks (#425): router/lib/orbo/orange.uc,
// uplinkdev.uc, and what wan.uc, ports.uc and wizard.uc do with them. Login and password are made up.

'use strict';

import { test, eq, ok, done } from 't';
import * as O from 'orbo.orange';
import * as D from 'orbo.uplinkdev';
import * as W from 'orbo.wan';
import * as P from 'orbo.ports';
import * as Z from 'orbo.wizard';
import * as L from 'orbo.safeapply';
import * as U from 'orbo.uciops';
import * as F from 'wizardfx';

const MAC = '02:11:22:AA:BB:CC';

/* Computed with python3 hashlib: login fti/abc1234, password xyz9876, id "E", salt "FGHIJKLMNOPQRSTU". */
const AUTH = '00000000000000000000001a0900000558010341010d6674692f616263313233343c12464748494a4b4c4d4e4f505152535455031345aec2f059e3a574ecf57eac867196064a';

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

/** Sections without `.index`, so a section removed and added again compares equal. */
function plain(conf) {
	const out = {};

	for (let name in sort(keys(conf))) {
		out[name] = { ...conf[name] };
		delete out[name]['.index'];
	}

	return out;
}

const orange = (o) => ({ interface: 'wan', name: 'Fiber', proto: 'dhcp', orange: { username: 'fti/abc1234', macaddr: MAC, auth: AUTH, ...(o ?? {}) } });
const dhcp = { interface: 'wan', name: 'Fiber', proto: 'dhcp' };

test('md5: against python3 hashlib', () => {
	const rep = (c, n) => { let s = ''; while (length(s) < n) s += c; return s; };

	eq(O.md5(''), 'd41d8cd98f00b204e9800998ecf8427e');
	eq(O.md5('abc'), '900150983cd24fb0d6963f7d28e17f72');
	eq(O.md5(rep('a', 55)), 'ef1772b6dff9a122358552954ad0df65');
	eq(O.md5(rep('a', 56)), '3b0c8ac703f828b04c6c197006d17218');
	eq(O.md5(rep('b', 64)), '0b649bcb5a82868817fec9a6e709d233');
	eq(O.md5(rep('c', 130)), '4b2b46399ab7875830ebe312846fe075');
});

test('authentication value: against a vector computed apart', () => {
	let random = '';

	for (let i = 200; i < 217; i++)
		random += chr(i);

	const v = O.auth_value('fti/abc1234', 'xyz9876', random);

	eq(v, AUTH);
	// 11 zeros, 9 fixed bytes, then three blocks whose length counts their two bytes of header.
	eq(length(v) / 2, 11 + 9 + (2 + 11) + 18 + 19);
	ok(index(v, hexenc('xyz9876')) < 0, 'the password is not in it');
});

test('Orange on: the options a Livebox sends, one MAC address everywhere', () => {
	const c = edit(edit(F.stock_router(), dhcp, 'wan'), orange(), 'wan'), n = c.network;

	eq(n.wan.device, 'wan.832');
	eq(n.wan6.device, 'wan.832');
	eq(plain({ d: n.orbo_dev_wan }).d, { '.type': 'device', '.name': 'orbo_dev_wan', '.anonymous': false, name: 'wan.832', type: '8021q',
		ifname: 'wan', vid: '832', macaddr: '02:11:22:aa:bb:cc', egress_qos_mapping: ['6:6'] });
	eq(n.wan.clientid, '01021122aabbcc');
	eq(n.wan6.clientid, '00030001021122aabbcc');
	eq([n.wan.vendorid, n.wan.hostname, n.wan.broadcast, n.wan.defaultreqopts], ['sagem', '*', '1', '0']);
	eq([n.wan.proto, n.wan.secretopts], ['orbo_dhcp', [`90:${AUTH}`]], 'the value is not in what OpenWrt\'s scripts read');
	eq(n.wan.sendopts, ['77:2b46535644534c5f6c697665626f782e496e7465726e65742e736f66746174686f6d652e4c697665626f7836']);
	eq(n.wan6.secretopts, [`11:${AUTH}`]);
	eq(n.wan6.sendopts, ['15:FSVDSL_livebox.Internet.softathome.Livebox6', '16:0000040e0005736167656d', '17:000005580006000e495056365f524551554553544544']);
	eq([n.wan6.proto, n.wan6.reqaddress, n.wan6.reqprefix, n.wan6.reqopts, n.wan6.skpriority], ['orbo_dhcpv6', 'none', 'auto', '17 23 24', '6']);
	eq(O.lines_of(c), { wan: 'wan.832' });
	ok(index(sprintf('%J', c.orbo), AUTH) < 0, 'the value is only in network');
});

test('Orange off: exactly what was there, whatever comes next', () => {
	const before = edit(F.stock_router(), dhcp, 'wan');

	before.network.wan.hostname = 'my-router';
	before.network.wan.reqopts = '42';
	before.network.wan6.reqprefix = '60';
	before.network.wan6.disabled = '1';

	const on = edit(before, orange(), 'wan');

	eq(on.network.wan6.disabled, null, 'IPv6 comes on with the profile');

	const off = edit(on, dhcp, 'wan');

	eq(plain(off.network), plain(before.network));
	eq(plain(off.orbo), plain(before.orbo));
	eq(plain(off.firewall), plain(before.firewall));

	const ppp = edit(on, { interface: 'wan', name: 'Fiber', proto: 'pppoe', pppoe: { username: 'u', password: 'p', vlan: 835 } }, 'wan').network;

	eq([ppp.wan.device, ppp.wan.secretopts, ppp.wan.clientid, ppp.orbo_dev_wan], ['wan.835', null, null, null]);
});

test('Orange without wan6: added, in the wan zone, and taken away', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan');

	delete cfg.network.wan6;

	for (let name, s in cfg.firewall)
		if (s.name == 'wan')
			s.network = ['wan'];

	const on = edit(cfg, orange(), 'wan');
	const zone = filter(values(on.firewall), (s) => s.name == 'wan')[0];

	eq(on.network.wan6.proto, 'orbo_dhcpv6');
	eq(zone.network, ['wan', 'wan6']);

	const off = edit(on, dhcp, 'wan');

	eq(plain(off.network), plain(cfg.network));
	eq(plain(off.firewall), plain(cfg.firewall));
});

test('Orange with wan6 as an alias of wan: the alias is put back', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan');

	cfg.network.wan6.device = '@wan';

	const on = edit(cfg, orange(), 'wan');

	eq(on.network.wan6.device, 'wan.832');
	eq(edit(on, dhcp, 'wan').network.wan6.device, '@wan');
});

test('Orange edited: no password keeps the value, a new MAC address goes everywhere', () => {
	const on = edit(edit(F.stock_router(), dhcp, 'wan'), orange(), 'wan');

	eq(edit(on, orange({ auth: null }), 'wan'), on, 'nothing changes');

	const c = edit(on, orange({ auth: null, macaddr: '02:00:00:00:00:01' }), 'wan').network;

	eq([c.orbo_dev_wan.macaddr, c.wan.clientid, c.wan6.clientid], ['02:00:00:00:00:01', '01020000000001', '00030001020000000001']);
	eq([c.wan.proto, c.wan.secretopts], ['orbo_dhcp', on.network.wan.secretopts]);

	// Orbo was removed (`orbo-orange release`), then installed again: the value is in `sendopts`.
	const kept = copy(on), w = kept.network.wan, w6 = kept.network.wan6;

	w.proto = 'dhcp';
	w.sendopts = [...w.secretopts, ...w.sendopts];
	w6.proto = 'dhcpv6';
	w6.sendopts = [...w6.secretopts, ...w6.sendopts];
	delete w.secretopts;
	delete w6.secretopts;

	const back = edit(kept, orange({ auth: null }), 'wan').network;

	for (let i in ['wan', 'wan6'])
		for (let o in ['proto', 'sendopts', 'secretopts'])
			eq(back[i][o], on.network[i][o], `an edit takes it back: ${i} ${o}`);

	const again = edit(edit(on, orange({ auth: '00ff' }), 'wan'), dhcp, 'wan').network;

	eq([again.wan.proto, again.wan.sendopts, again.wan.secretopts, again.wan.vendorid], ['dhcp', null, null, null], 'editing does not lose what to put back');
});

test('the VLAN and MAC address of a DHCP uplink', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan');
	const v = edit(cfg, { ...dhcp, vlan: 100 }, 'wan');

	eq([v.network.wan.device, v.network.wan6.device, v.network.orbo_dev_wan], ['wan.100', 'wan.100', null]);

	const m = edit(v, { ...dhcp, vlan: 100, macaddr: MAC }, 'wan').network.orbo_dev_wan;

	eq([m.name, m.type, m.macaddr], ['wan.100', '8021q', '02:11:22:aa:bb:cc']);

	const p = edit(cfg, { ...dhcp, macaddr: MAC }, null);

	eq([p.network.orbo_dev_wan.name, p.network.orbo_dev_wan.type, p.network.wan.device], ['wan', null, 'wan']);
	eq(plain(edit(p, dhcp, 'wan').network), plain(cfg.network));
});

test('the board\'s own section for the port: only its MAC address changes, and comes back', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan');

	cfg.network.board = sec('device', 'board', 20, { name: 'wan', macaddr: 'aa:00:00:00:00:01', mtu: '1500' });

	const on = edit(cfg, { ...dhcp, macaddr: MAC }, 'wan');

	eq(on.network.board.macaddr, '02:11:22:aa:bb:cc');
	eq(on.network.orbo_dev_wan, null);
	eq(D.mac_of(on.network, 'wan'), '02:11:22:aa:bb:cc');
	eq(edit(on, { ...dhcp, macaddr: MAC }, 'wan'), on, 'twice is once');
	eq(plain(edit(on, dhcp, 'wan').network), plain(cfg.network));
	eq(D.mac_of(cfg.network, 'wan'), null, 'the board\'s address is not shown as a setting');
	eq(plain(edit(edit(on, orange(), 'wan'), dhcp, 'wan').network), plain(cfg.network));
});

test('the user\'s own section for VLAN 832 is borrowed, not replaced', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan');

	cfg.network.mine = sec('device', 'mine', 20, { name: 'wan.832', type: '8021q', ifname: 'wan', vid: '832', egress_qos_mapping: ['0:6', '1:0'] });

	const on = edit(cfg, orange(), 'wan').network;

	eq([on.mine.macaddr, on.mine.egress_qos_mapping, on.orbo_dev_wan], ['02:11:22:aa:bb:cc', ['6:6'], null]);
	eq(plain(edit(edit(cfg, orange(), 'wan'), dhcp, 'wan').network), plain(cfg.network));
});

test('the smart queue follows the uplink\'s device', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan');

	cfg.sqm = { q: sec('queue', 'q', 0, { interface: 'wan', enabled: '1' }), other: sec('queue', 'other', 1, { interface: 'lan1' }) };

	const on = edit(cfg, orange(), 'wan');

	eq([on.sqm.q.interface, on.sqm.other.interface], ['wan.832', 'lan1']);
	eq(edit(on, dhcp, 'wan').sqm, cfg.sqm);
});

test('port roles: Orange moves with its port, and survives access point mode', () => {
	const ports = F.ROUTER_PORTS;
	const on = edit(edit(F.stock_router(), dhcp, 'wan'), orange(), 'wan');
	const roles = P.roles_of(ports, on.network);

	eq(roles.wan, 'wan');

	const moved = apply_ops(on, P.role_ops(ports, on, { ...roles, wan: 'lan', lan1: 'wan' })).network;

	eq([moved.wan.device, moved.wan6.device, moved.orbo_dev_wan.name, moved.orbo_dev_wan.ifname], ['lan1.832', 'lan1.832', 'lan1.832', 'lan1']);
	eq([moved.orbo_dev_wan.vid, moved.orbo_dev_wan.egress_qos_mapping, moved.orbo_dev_wan.macaddr], ['832', ['6:6'], '02:11:22:aa:bb:cc']);

	const all_lan = {};

	for (let p in ports)
		all_lan[p.device] = 'lan';

	const ap = apply_ops(on, P.role_ops(ports, on, all_lan));

	eq(ap.network.wan.disabled, '1');
	eq(O.lines_of(ap), {}, 'no priority rules meanwhile');

	const back = apply_ops(ap, P.role_ops(ports, ap, roles));

	eq([back.network.wan.device, back.network.wan.disabled, back.network.orbo_dev_wan.name], ['wan.832', null, 'wan.832']);
	eq(O.lines_of(back), { wan: 'wan.832' });
});

test('port roles: a MAC address on the port itself moves, and is not left on a LAN port', () => {
	const ports = F.ROUTER_PORTS;
	const on = edit(edit(F.stock_router(), dhcp, 'wan'), { ...dhcp, macaddr: MAC }, 'wan');
	const roles = P.roles_of(ports, on.network);

	// lan1 was off: Orbo's own section for it is deleted in the same change set.
	on.network.orbo_port_lan1 = sec('device', 'orbo_port_lan1', 30, { name: 'lan1', enabled: '0' });

	const moved = apply_ops(on, P.role_ops(ports, on, { ...roles, wan: 'lan', lan1: 'wan' })).network;

	eq([moved.wan.device, moved.orbo_dev_wan.name, moved.orbo_port_lan1], ['lan1', 'lan1', null]);

	const all_lan = {};

	for (let p in ports)
		all_lan[p.device] = 'lan';

	eq(apply_ops(on, P.role_ops(ports, on, all_lan)).network.orbo_dev_wan, null);
});

test('checks', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan'), on = edit(cfg, orange(), 'wan');
	const bad = (o, c, egress) => {
		const out = {};

		for (let x in W.uplink_errors({ interface: 'wan', proto: 'dhcp', ...o }, { cfg: c ?? cfg, egress: egress ?? (() => true) }))
			out[x[0]] = x[1];

		return out;
	};
	const good = { username: 'fti/abc1234', password: 'xyz9876', macaddr: MAC };

	eq(bad({ orange: good }), {});
	eq(bad({ orange: good }, cfg, () => false), { proto: 'not-supported' });
	eq(bad({ orange: {} }), { 'orange.username': 'required', 'orange.password': 'required', 'orange.macaddr': 'required' });
	eq(bad({ orange: { ...good, username: 'abc1234' } }), { 'orange.username': 'bad-value' });
	eq(bad({ orange: { ...good, username: 'fti/a b' } }), { 'orange.username': 'bad-value' });
	eq(bad({ orange: { ...good, password: "a'\nb" } }), { 'orange.password': 'bad-value' });

	for (let m in ['02:11:22:aa:bb', '01:11:22:aa:bb:cc', '00:00:00:00:00:00', 'x'])
		eq(bad({ orange: { ...good, macaddr: m } }), { 'orange.macaddr': 'bad-value' }, m);

	const no_pw = { username: 'fti/abc1234', macaddr: MAC };

	eq(bad({ orange: no_pw }), { 'orange.password': 'required' });
	eq(bad({ orange: no_pw }, on), {}, 'saved');
	eq(bad({ orange: { ...no_pw, username: 'fti/other12' } }, on), { 'orange.password': 'required' }, 'another login');
	eq(bad({ vlan: 0, macaddr: 'zz' }), { vlan: 'out-of-range', macaddr: 'bad-value' });
	eq(bad({ vlan: 4094, macaddr: MAC }), {});
});

test('wizard: the plan reads it back without the password, and staging it changes nothing', () => {
	const on = edit(edit(F.stock_router(), dhcp, 'wan'), orange(), 'wan');
	const u = Z.defaults_of(on, F.ROUTER_PORTS, {}).internet.uplinks[0];

	eq(u, { interface: 'wan', proto: 'dhcp', name: 'Fiber', orange: { username: 'fti/abc1234', macaddr: '02:11:22:aa:bb:cc' } });
	eq(edit(on, u, 'wan'), on);

	const v = edit(on, { ...dhcp, vlan: 100, macaddr: MAC }, 'wan');

	eq(Z.defaults_of(v, F.ROUTER_PORTS, {}).internet.uplinks[0], { interface: 'wan', proto: 'dhcp', name: 'Fiber', vlan: 100, macaddr: '02:11:22:aa:bb:cc' });
});

test('status: a refused line, with its code when the answer has one', () => {
	const on = edit(edit(F.stock_router(), dhcp, 'wan'), orange(), 'wan');
	const st = (ip, replies) => W.overview(on, { interface: [{ interface: 'wan', up: true, 'ipv4-address': [{ address: ip, mask: 16 }] }] }, {}, [], [], replies).uplinks[0];

	eq([st('90.1.2.3').provider, st('90.1.2.3').refused], ['orange', null]);
	eq(st('172.19.4.5').refused, {});
	eq(st('172.19.4.5', { wan: { v4: '000005580a0001000201ffffffffff\n' } }).refused, { code: '0201' });
	eq(st('172.19.4.5', { wan: { v4: '\n', v6: '00000558000a0001000199ffffffffff' } }).refused, { code: '0199' });
	eq(O.code_of('0000055801020304'), null);
	eq(st('90.1.2.3', { wan: { v4: '0001000201ffffffffff' } }).refused, null);
});

test('the value never shows in what is about to change', () => {
	const cfg = edit(F.stock_router(), dhcp, 'wan'), b = U.builder(cfg);

	W.uplink_ops(b, orange(), 'wan');
	ok(index(sprintf('%J', b.ops()), AUTH) >= 0);
	ok(index(sprintf('%J', U.changes_of(b.ops(), 'x')), AUTH) < 0);
});

done();
