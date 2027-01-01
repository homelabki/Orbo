// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The TV box port (#425): router/lib/orbo/tv.uc, and what ports.uc, wizard.uc and libexec/orbo-tv do with it.
// The serial number and MAC address are made up.

'use strict';

import { test, eq, ok, done } from 't';
import * as T from 'orbo.tv';
import * as P from 'orbo.ports';
import * as W from 'orbo.wan';
import * as Z from 'orbo.wizard';
import * as K from 'orbo.packages';
import * as A from 'orbo.approval';
import * as L from 'orbo.safeapply';
import * as U from 'orbo.uciops';
import * as F from 'wizardfx';

const MAC = '02:11:22:AA:BB:CC';
const SERIAL = 'TEST00000000001';
// python3: enterprise 3561, then the three sub-options, each with its length.
const ID = '00:00:0d:e9:24:04:06:30:32:31:31:32:32:05:0f:54:45:53:54:30:30:30:30:30:30:30:30:30:30:31:06:09:4c:69:76:65:62:6f:78:20:34';
const ID_NO_SERIAL = '00:00:0d:e9:13:04:06:30:32:31:31:32:32:06:09:4c:69:76:65:62:6f:78:20:34';

const PORTS = F.ROUTER_PORTS;
const HOME = { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };

const dhcp = (id) => ({ interface: id ?? 'wan', name: 'Fiber', proto: 'dhcp' });
const bouygues = (id) => ({ ...dhcp(id), bouygues: { macaddr: MAC } });
const orange = (id) => ({ ...dhcp(id), orange: { username: 'fti/abc1234', macaddr: MAC, auth: 'aabb' } });

/** `ops` as orbo.apply takes them, applied to a copy of `cfg`. */
function run(cfg, ops) {
	if (length(ops)) {
		const existing = {};

		for (let c in L.configs_of(ops))
			existing[c] = keys(cfg[c] ?? {});

		eq([L.validate_ops(ops, 'x'), L.validate_against(ops, existing)], [null, null], 'ops can be staged');
	}

	return U.applied(cfg, ops);
}

function uplink(cfg, u, port) {
	const b = U.builder(cfg);

	W.uplink_ops(b, u, port);
	P.tv_follow(b, PORTS);

	return run(cfg, b.ops());
}

const roles = (cfg, r, tv) => run(cfg, P.role_ops(PORTS, cfg, { ...HOME, ...r }, tv));

/** Everything but the sections' positions. */
function plain(cfg) {
	const out = {};

	for (let c in sort(keys(cfg)))
		for (let n in sort(keys(cfg[c] ?? {}))) {
			const s = { ...cfg[c][n] };

			delete s['.index'];
			delete s['.anonymous'];
			out[`${c}.${n}`] = map(sort(keys(s)), (k) => [k, s[k]]);
		}

	return out;
}

const line = () => uplink(F.stock_router(), orange(), 'wan');

test('option 125: against bytes computed apart', () => {
	const g = T.PROFILES.orange.gateway;

	eq(T.gateway_option(g, MAC, SERIAL), ID);
	eq(T.gateway_option(g, MAC, ''), ID_NO_SERIAL);
	eq(T.gateway_option(g, null, SERIAL), null);
});

test('serial number: letters and digits, optional', () => {
	eq(map([null, {}, { serial: '' }, { serial: SERIAL }], T.errors), [[], [], [], []]);
	eq(T.errors('x'), [['tv', 'bad-value']]);
	eq(map(['a b', "x'; reboot", 'é', 12, 'x\n'], (serial) => T.errors({ serial })[0]), map([1, 2, 3, 4, 5], () => ['tv.serial', 'bad-value']));
	eq(T.errors({ serial: 'A123456789012345678901234567890123' }), [['tv.serial', 'too-long']]);
});

test('only offered on an uplink whose provider has a TV service', () => {
	eq(T.read(F.stock_router()), null);
	eq(T.read(line()), { provider: 'orange', uplink: 'wan', serial: '' });

	const off = line();

	off.network.wan.disabled = '1';
	eq(T.read(off), null, 'the uplink is off');

	const r = { ...HOME, lan4: 'tv' };

	eq(P.validate_roles(PORTS, r, null, false), { 'roles.lan4': 'no-tv' });
	eq(P.validate_roles(PORTS, r, null, false, 'wan'), null);
	eq(P.validate_roles(PORTS, { ...r, wan: 'lan' }, null, true, 'wan'), { 'roles.lan4': 'no-tv' }, 'the line loses its port');
	eq(P.validate_roles(PORTS, r, 'lan4', false, 'wan'), null, 'the browser\'s port: a warning, as for Guest');
});

test('a TV port: its network, the TV VLAN, DHCP options and zones', () => {
	const c = roles(line(), { lan4: 'tv' }, { serial: lc(SERIAL) }), n = c.network;

	eq(P.roles_of(PORTS, n), { ...HOME, lan4: 'tv' });
	eq(n.cfg030f15.ports, ['lan1', 'lan2', 'lan3'], 'out of Home\'s bridge');
	eq([n.orbo_tv_br.name, n.orbo_tv_br.type, n.orbo_tv_br.igmp_snooping, n.orbo_tv_br.ports], ['br-orbo-tv', 'bridge', '1', ['lan4']]);
	eq([n.orbo_tv.device, n.orbo_tv.proto, n.orbo_tv.ipaddr], ['br-orbo-tv', 'static', '192.168.50.1/24']);
	eq([n.orbo_tv_dev.name, n.orbo_tv_dev.type, n.orbo_tv_dev.ifname, n.orbo_tv_dev.vid], ['wan.840', '8021q', 'wan', '840']);
	eq(n.orbo_tv_dev.egress_qos_mapping, ['0:5', '1:5', '2:5', '3:5', '4:5', '5:5', '6:5', '7:5']);
	eq([n.orbo_tv_up.device, n.orbo_tv_up.ipaddr, n.orbo_tv_up.delegate], ['wan.840', '192.168.255.254/32', '0']);
	eq(c.dhcp.orbo_tv.dhcp_option, ['6,81.253.149.10,80.10.246.3', '15,orange.fr']);
	eq(c.dhcp.orbo_tv.dhcp_option_force, [`125,${ID}`]);
	eq([c.firewall.orbo_tv.input, c.firewall.orbo_tv.forward, c.firewall.orbo_tvwan.input, c.firewall.orbo_tvwan.forward, c.firewall.orbo_tvwan.masq],
		['REJECT', 'REJECT', 'DROP', 'DROP', '1']);
	eq(map(U.sections(c, 'firewall', 'forwarding'), (f) => `${f.src}>${f.dest}`), ['lan>wan', 'orbo_tv>wan', 'orbo_tv>orbo_tvwan']);
	eq(c.orbo.tv.serial, SERIAL);

	// Internet stays as it was.
	const before = line().network;

	for (let s in ['wan', 'wan6', 'orbo_dev_wan', 'lan'])
		eq(n[s], before[s], s);
});

test('the serial number alone, more ports, no change: only what is needed', () => {
	const c = roles(line(), { lan4: 'tv' });

	eq(c.dhcp.orbo_tv.dhcp_option_force, [`125,${ID_NO_SERIAL}`]);
	eq(P.role_ops(PORTS, c, { ...HOME, lan4: 'tv' }), []);
	eq(P.role_ops(PORTS, c, { ...HOME, lan4: 'tv' }, {}), []);

	const d = roles(c, { lan4: 'tv' }, { serial: SERIAL });

	eq(d.dhcp.orbo_tv.dhcp_option_force, [`125,${ID}`]);
	eq(roles(d, { lan4: 'tv', lan2: 'tv' }).network.orbo_tv_br.ports, ['lan4', 'lan2']);
	eq(roles(d, { lan2: 'tv' }).orbo.tv.serial, SERIAL, 'moved to another port');
	eq(plain(roles(d, { lan4: 'tv' }, { serial: '' })), plain(c));
});

test('the last TV port or the provider goes: nothing is left', () => {
	const before = line(), c = roles(before, { lan4: 'tv' }, { serial: SERIAL });

	eq(plain(roles(c, {})), plain(before));

	// Another provider, or none: the port is a Home port again.
	eq(plain(uplink(c, dhcp())), plain(uplink(before, dhcp())));
	eq(P.roles_of(PORTS, uplink(c, dhcp()).network), HOME);

	// Straight to a provider without a TV service (#425): the same as if there had never been a TV port.
	for (let next in [{ ...dhcp(), sfr: {} }, { ...dhcp(), sfr: { macaddr: MAC } }]) {
		const after = uplink(c, next, 'wan');

		eq(plain(after), plain(uplink(before, next, 'wan')));
		eq(filter(keys(plain(after)), (k) => match(k, /tv/)), []);
		eq(P.roles_of(PORTS, after.network), HOME);
		eq([after.orbo.provider_wan.provider, T.read(after)], ['sfr', null]);

		// And on to plain DHCP: what Orange replaced is back.
		eq(plain(uplink(after, dhcp(), 'wan')), plain(uplink(F.stock_router(), dhcp(), 'wan')));
	}

	// New settings for the same provider leave it alone, but its MAC address is in the DHCP option.
	const other = uplink(c, { ...orange(), orange: { ...orange().orange, macaddr: '06:99:88:00:00:01' } });

	eq(P.roles_of(PORTS, other.network).lan4, 'tv');
	ok(index(other.dhcp.orbo_tv.dhcp_option_force[0], '04:06:30:36:39:39:38:38') > 0);
});

/* ── Bouygues: the streams come on the Internet line ─────────────────── */

test('Bouygues: no TV VLAN, multicast from wan to the box\'s network only', () => {
	const on = uplink(F.stock_router(), bouygues(), 'wan'), c = roles(on, { lan4: 'tv' }, { serial: SERIAL }), n = c.network;

	eq(T.read(on), { provider: 'bouygues', uplink: 'wan', serial: '' });
	eq(P.roles_of(PORTS, n), { ...HOME, lan4: 'tv' });
	eq([n.orbo_tv_br.ports, n.orbo_tv.ipaddr, n.orbo_tv_up, n.orbo_tv_dev], [['lan4'], '192.168.50.1/24', null, null]);
	eq([c.dhcp.orbo_tv.dhcp_option, c.dhcp.orbo_tv.dhcp_option_force], [['6,194.158.122.10,194.158.122.15'], null]);
	eq(c.orbo.tv.serial, null, 'nothing of the Bbox is told to the box');

	const f = c.firewall;

	eq([f.orbo_tvwan, f.orbo_tv_tvwan], [null, null]);
	eq(map(U.sections(c, 'firewall', 'forwarding'), (x) => `${x.src}>${x.dest}`), ['lan>wan', 'orbo_tv>wan']);

	// Everything it lets in from the Internet: IGMP to the router, multicast to the box.
	const opened = filter(U.sections(c, 'firewall', 'rule'), (r) => match(r['.name'], /^orbo_tv/) && r.src == 'wan');

	eq(sort(map(opened, (r) => join(' ', [r.target, r.proto, r.dest ?? '-', r.dest_ip ?? '-']))),
		['ACCEPT igmp - -', 'ACCEPT udp orbo_tv 224.0.0.0/4', 'NOTRACK udp - 224.0.0.0/4']);

	// The line itself is not touched: no Internet cut for a TV port.
	for (let s in ['wan', 'wan6', 'orbo_dev_wan', 'lan'])
		eq(n[s], on.network[s], s);

	eq(K.features_in_use(c), ['igmpproxy']);
	eq(P.role_ops(PORTS, c, { ...HOME, lan4: 'tv' }, {}), [], 'the same again changes nothing');
	eq(plain(roles(c, {})), plain(on), 'the last TV port goes');
	eq(plain(uplink(c, dhcp(), 'wan')), plain(uplink(on, dhcp(), 'wan')), 'the provider goes');
});

test('from Orange to Bouygues and back with a TV port: the port stays, the rest is the new provider\'s', () => {
	for (let id in ['wan', 'wan2']) {
		const r = id == 'wan' ? {} : { lan1: 'wan2' }, port = id == 'wan' ? 'wan' : 'lan1';
		const base = id == 'wan' ? F.stock_router() : roles(F.stock_router(), r);
		const o = uplink(base, orange(id), port), y = uplink(base, bouygues(id), port);
		const tv_o = roles(o, { ...r, lan4: 'tv' }, { serial: SERIAL }), tv_y = roles(y, { ...r, lan4: 'tv' });

		eq(plain(uplink(tv_o, bouygues(id), port)), plain(tv_y), `${id}: Orange to Bouygues, serial number gone`);
		eq(plain(uplink(tv_y, orange(id), port)), plain(roles(o, { ...r, lan4: 'tv' })), `${id}: Bouygues to Orange`);
		eq(plain(roles(uplink(uplink(tv_o, bouygues(id), port), orange(id), port), r)), plain(o), `${id}: there, back and off`);
	}
});

test('Bouygues in the wizard', () => {
	const cfg = F.stock_router(), ctx = { cfg, ports: PORTS, zones: F.ZONES };
	const plan = { ...F.router_plan(), ports: { roles: { ...HOME, lan4: 'tv' } }, internet: { mode: 'single', uplinks: [bouygues()] } };

	eq(filter(Z.validate_plan(plan, ctx).errors, (e) => index(e.field, 'ports') == 0), []);

	const c = run(cfg, Z.plan_ops(plan, ctx));

	eq([c.firewall.orbo_tvwan_streams.src, c.network.orbo_tv_up], ['wan', null]);
	eq(Z.defaults_of(c, PORTS, {}).ports, plan.ports);
	eq(filter(Z.plan_ops(plan, { ...ctx, cfg: c }), (o) => match(sprintf('%J', o), /tv/)), []);
});

/* ── the box keeps to the provider's line ────────────────────────────── */

const status = (o) => ({ up: true, l3_device: 'lan1.100', 'ipv4-address': [{ address: '89.0.0.77', mask: 24 }],
	route: [{ target: '89.0.0.0', mask: 24, nexthop: '0.0.0.0' }, { target: '0.0.0.0', mask: 0, nexthop: '89.0.0.1' }], ...(o ?? {}) });

test('two lines without dual WAN: ip rules and a table of its own', () => {
	const two = roles(F.stock_router(), { lan1: 'wan2' });

	for (let u in [orange('wan2'), bouygues('wan2')]) {
		const c = roles(uplink(two, u, 'lan1'), { lan1: 'wan2', lan4: 'tv' }), n = c.network;

		eq([n.orbo_tv_local.src, n.orbo_tv_local.lookup, n.orbo_tv_local.suppress_prefixlength, n.orbo_tv_local.priority], ['192.168.50.0/24', 'main', '0', '902']);
		eq([n.orbo_tv_back.dest, n.orbo_tv_back.lookup, n.orbo_tv_back.suppress_prefixlength, n.orbo_tv_back.priority], ['192.168.50.0/24', 'main', '0', '902']);
		eq([n.orbo_tv_line.src, n.orbo_tv_line.lookup, n.orbo_tv_line.priority], ['192.168.50.0/24', T.TABLE, '903']);

		const asked = [], line = T.line_of(c, (x) => { push(asked, x); return status(); });

		eq([asked, line], [['wan2'], { port: 'lan1', device: 'lan1.100', gateway: '89.0.0.1' }]);
		eq(T.route_cmd(line), 'ip -4 route replace default via 89.0.0.1 dev lan1.100 onlink table 903');

		// The line is down, or has no default route: the table is emptied, the port still known.
		for (let st in [null, status({ up: false }), status({ route: [] }), status({ l3_device: 'x; reboot' })])
			eq(T.line_of(c, () => st), { port: 'lan1', device: null, gateway: null });
	}

	eq(T.line_of(two, () => status()), null, 'no TV port');
	eq([T.route_cmd(null), T.route_cmd({ port: 'lan1' })], ['ip -4 route flush table 903 2>/dev/null', 'ip -4 route flush table 903 2>/dev/null']);

	// The box's network moves: the rules follow.
	const c = roles(line(), { lan4: 'tv' });

	c.network.lan.ipaddr = '192.168.50.1';
	eq(roles(c, { lan4: 'tv' }, {}).network.orbo_tv_line.src, '192.168.51.0/24');
});

test('merging of received packets: only turned off where it is on and can be', () => {
	eq(map(['rx-gro-list: on\n', 'a: on\nrx-gro-list: on\nb: off\n', 'rx-gro-list: off\n', 'rx-gro-list: on [fixed]\n', 'x-rx-gro-list: on\n', '', null], T.merges),
		[true, true, false, false, false, false, false]);
});

test('libexec/orbo-tv compiles as a module', () => {
	global.ORBO_TV_TEST = true;
	eq(type(loadfile(sourcepath(0, true) + '/../../libexec/orbo-tv')().main), 'function');
});

test('the line moves to another port: the TV VLAN follows', () => {
	const c = roles(roles(line(), { lan4: 'tv' }), { lan4: 'tv', wan: 'lan', lan1: 'wan' });

	eq([c.network.wan.device, c.network.orbo_tv_dev.name, c.network.orbo_tv_up.device, c.network.orbo_tv_dev.ifname], ['lan1.832', 'lan1.840', 'lan1.840', 'lan1']);
	eq(P.roles_of(PORTS, c.network), { ...HOME, lan4: 'tv', wan: 'lan', lan1: 'wan' });
});

test('Orange on the second line', () => {
	const two = roles(F.stock_router(), { lan1: 'wan2' });
	const c = roles(uplink(two, orange('wan2')), { lan1: 'wan2', lan4: 'tv' });

	eq(c.network.orbo_tv_dev.name, 'lan1.840');
	eq([c.mwan3.orbo_tv_line.interface, c.mwan3.orbo_tv_only.use_member, c.mwan3.orbo_tv.src_ip], ['wan2', ['orbo_tv_line'], '192.168.50.0/24']);
});

test('dual WAN: the box\'s rule comes before the default one, once', () => {
	const order = (ops) => filter(ops, (o) => o.op == 'order');
	const c = line();

	eq(order(P.role_ops(PORTS, c, { ...HOME, lan4: 'tv' })), [{ op: 'order', config: 'mwan3', sections: ['orbo_tv'] }]);
	eq(order(P.role_ops(PORTS, roles(c, { lan4: 'tv' }), { ...HOME, lan3: 'tv', lan4: 'tv' })), []);

	// Without mwan3 (not installed) nothing is written for it.
	delete c.mwan3;
	eq(filter(P.role_ops(PORTS, c, { ...HOME, lan4: 'tv' }), (o) => o.config == 'mwan3'), []);
});

test('the box\'s network keeps clear of the others', () => {
	const c = line();

	c.network.lan.ipaddr = '192.168.48.1';
	c.network.lan.netmask = '255.255.252.0';
	eq(roles(c, { lan4: 'tv' }).network.orbo_tv.ipaddr, '192.168.52.1/24');

	// Home moves onto it later: the next change moves the box's network.
	const d = roles(line(), { lan4: 'tv' });

	d.network.lan.ipaddr = '192.168.50.1';
	eq(roles(d, { lan4: 'tv' }, {}).network.orbo_tv.ipaddr, '192.168.51.1/24');
});

test('round trip: 200 random role changes with TV ports, chained', () => {
	let seed = 425, c = line();
	const rnd = (n) => { seed = (seed * 1103515245 + 12345) % 2147483648; return int(seed / 65536) % n; };

	for (let i = 0; i < 200; i++) {
		const r = {};

		for (let p in PORTS)
			r[p.device] = ['lan', 'lan', 'guest', 'iot', 'tv', 'tv', 'off'][rnd(7)];

		r[PORTS[rnd(5)].device] = 'wan';
		c = U.applied(c, P.role_ops(PORTS, c, r));

		if (sprintf('%J', P.roles_of(PORTS, c.network)) != sprintf('%J', r) || (c.network.orbo_tv_up != null) != ('tv' in values(r))) {
			eq(P.roles_of(PORTS, c.network), r, `change ${i}`);
			break;
		}
	}

	c = roles(c, {});
	eq(filter(keys(plain(c)), (k) => match(k, /tv/)), []);
});

/* ── the wizard and other modes ──────────────────────────────────────── */

test('wizard: the TV port with the Orange line, read back, and gone in every other mode', () => {
	const cfg = F.stock_router(), ctx = { cfg, ports: PORTS, zones: F.ZONES };
	const plan = { ...F.router_plan(), ports: { roles: { ...HOME, lan4: 'tv' }, tv: { serial: SERIAL } } };

	const codes = (p) => map(filter(Z.validate_plan(p, ctx).errors, (e) => index(e.field, 'ports') == 0), (e) => [e.field, e.code]);

	eq(codes(plan), [['ports.roles.lan4', 'no-tv']]);

	plan.internet = { mode: 'single', uplinks: [orange()] };
	eq(codes(plan), []);
	eq(codes({ ...plan, ports: { ...plan.ports, tv: { serial: '?' } } }), [['ports.tv.serial', 'bad-value']]);
	ok('igmpproxy' in Z.router_features(plan) && !('igmpproxy' in Z.router_features(F.router_plan())));

	const c = run(cfg, Z.plan_ops(plan, ctx));

	eq(c.dhcp.orbo_tv.dhcp_option_force, [`125,${ID}`]);
	eq(c.network.orbo_tv_dev.name, 'wan.840');
	eq(Z.defaults_of(c, PORTS, {}).ports, plan.ports);

	const again = { ...ctx, cfg: c };

	eq(filter(Z.plan_ops(plan, again), (o) => match(sprintf('%J', o), /tv/)), [], 'the same plan changes nothing');

	// Another provider in the plan (#425): the role is refused, without it nothing is left.
	const sfr = { ...plan, internet: { mode: 'single', uplinks: [{ ...dhcp(), sfr: {} }] } };

	eq(codes(sfr), [['ports.roles.lan4', 'no-tv']]);

	const moved = run(c, Z.plan_ops({ ...sfr, ports: { roles: HOME } }, again));

	eq(filter(keys(plain(moved)), (k) => match(k, /tv/)), []);
	eq([moved.orbo.provider_wan.provider, P.roles_of(PORTS, moved.network)], ['sfr', HOME]);

	for (let p in [{ ...F.router_plan() }, { ...plan, internet: { mode: 'ap', uplinks: [] } }, { ...plan, internet: { mode: 'switch', uplinks: [] }, ports: { roles: { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' } } }]) {
		const left = run(c, Z.plan_ops(p, again));

		eq(filter(keys(plain(left)), (k) => match(k, /tv/)), [], p.internet.mode);
		eq(P.roles_of(PORTS, left.network).lan4, p.internet.mode == 'single' ? 'iot' : 'lan', p.internet.mode);
	}
});

/* ── igmpproxy ───────────────────────────────────────────────────────── */

test('igmpproxy: wanted while a port is the TV box\'s', () => {
	const c = line();

	eq(K.features_in_use(c), []);
	eq(K.features_in_use(roles(c, { lan4: 'tv' })), ['igmpproxy']);
	eq(K.want_of({ features: ['igmpproxy', 'nope'], reason: 'upgrade' }).features, ['igmpproxy']);
});

test('igmpproxy: the TV service to the box, and no other network', () => {
	const c = roles(line(), { lan4: 'tv' }), dev = { orbo_tv: { device: 'br-orbo-tv', index: '9' }, orbo_tv_up: { device: 'wan.840', index: '12' } };
	const text = T.conf_text(c, (n) => dev[n]);

	eq(slice(split(text, '\n'), 1), [
		'# 12 9', 'quickleave', 'phyint wan.840 upstream ratelimit 0 threshold 1', '\taltnet 0.0.0.0/0',
		'phyint br-orbo-tv downstream ratelimit 0 threshold 1', '',
	]);
	eq(T.conf_text(c, (n) => n == 'orbo_tv' ? dev[n] : null), null, 'the TV service is down');
	eq(T.conf_text(line(), (n) => dev[n]), null, 'no TV port');
});

test('igmpproxy: Bouygues, from the Internet line; started again when its address changes', () => {
	const c = roles(uplink(F.stock_router(), bouygues(), 'wan'), { lan4: 'tv' });
	const conf = (address) => T.conf_text(c, (n) => ({
		orbo_tv: { device: 'br-orbo-tv', index: '9', address: '192.168.50.1' }, wan: { device: 'wan.100', index: '12', address },
	})[n]);

	eq(slice(split(conf('89.0.0.77'), '\n'), 1), [
		'# 12 9 89.0.0.77', 'quickleave', 'phyint wan.100 upstream ratelimit 0 threshold 1', '\taltnet 0.0.0.0/0',
		'phyint br-orbo-tv downstream ratelimit 0 threshold 1', '',
	]);
	ok(conf('89.0.0.77') != conf('89.0.0.78') && conf('89.0.0.77') == conf('89.0.0.77'));
	eq(T.conf_text(c, (n) => n == 'orbo_tv' ? { device: 'br-orbo-tv', index: '9' } : null), null, 'the line is down');
});

const phy = (i, network, direction, altnet) => ({ '.type': 'phyint', '.name': `p${i}`, '.index': i, network, direction, zone: network, ...(altnet ? { altnet } : {}) });

test('igmpproxy: the package\'s own configuration is told from the user\'s', () => {
	const stock = { g: { '.type': 'igmpproxy', '.name': 'g', '.index': 0, quickleave: '1' }, p1: phy(1, 'wan', 'upstream', ['192.168.1.0/24']), p2: phy(2, 'lan', 'downstream') };

	ok(T.stock_conf(null) && T.stock_conf(stock));
	ok(!T.stock_conf({ ...stock, p1: phy(1, 'iptv', 'upstream', ['0.0.0.0/0']) }));
	ok(!T.stock_conf({ ...stock, p3: phy(3, 'tv', 'downstream') }));
});

/* ── device approval ─────────────────────────────────────────────────── */

test('device approval leaves the box alone', () => {
	const c = roles(line(), { lan4: 'tv' });
	const i = (name, dev, proto) => ({ interface: name, up: true, proto: proto ?? 'static', l3_device: dev });

	eq(map(A.home_networks(c, { interface: [i('lan', 'br-lan'), i('orbo_tv', 'br-orbo-tv'), i('orbo_tv_up', 'wan.840'), i('wan', 'wan.832', 'dhcp')] }), (n) => n.name), ['lan']);
});

done();
