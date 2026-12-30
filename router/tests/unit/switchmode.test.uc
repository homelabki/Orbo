// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Switch mode (#401): a Realtek switch as OpenWrt configures it (one VLAN-aware bridge named `switch`, Home on
// `switch.1`, no WAN, no wireless, no firewall), and a router turned into a switch and back.

'use strict';

import { test, eq, ok, done } from 't';
import { conf, stock_router, ROUTER_PORTS, router_plan, ctx_of, apply_ops } from 'wizardfx';
import * as P from 'orbo.ports';
import * as S from 'orbo.switchmode';
import * as M from 'orbo.mesh';
import * as U from 'orbo.uciops';
import * as W from 'orbo.wizard';
import * as L from 'orbo.safeapply';

function names(n) {
	const out = [];

	for (let i = 1; i <= n; i++)
		push(out, `lan${i}`);

	return out;
}

const board_of = (n) => ({ network: { lan: { ports: names(n), protocol: 'static' } } });

/** config_generate on realtek: the ports of the VLAN are one string, without flags. */
function realtek(n) {
	return conf({
		network: [
			['loopback', 'interface', { device: 'lo', proto: 'static', ipaddr: '127.0.0.1', netmask: '255.0.0.0' }],
			['switch', 'device', { name: 'switch', type: 'bridge', macaddr: '02:00:00:00:00:01' }],
			['lan_vlan', 'bridge-vlan', { device: 'switch', vlan: '1', ports: join(' ', names(n)) }],
			['lan', 'interface', { device: 'switch.1', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0' }],
		],
		system: [['cfg01e48a', 'system', { hostname: 'OpenWrt', timezone: 'UTC' }, true]],
		orbo: [['main', 'orbo', {}]],
	});
}

const all = (n, r, over) => {
	const out = {};

	for (let d in names(n))
		out[d] = r;

	return { ...out, ...(over ?? {}) };
};

/** setRoles in switch mode, as the plugin does it. */
function set_roles(cfg, ports, roles) {
	const b = U.builder(cfg);

	P.port_ops(b, ports, S.port_roles(ports, cfg.network, roles), {});
	S.vlan_ops(b, ports, roles);

	return b.ops();
}

function switch_plan(roles) {
	const p = router_plan();

	p.internet = { mode: 'switch', uplinks: [] };
	p.ports.roles = roles;
	p.wifi = { country: 'US', networks: [] };

	return p;
}

function run_plan(cfg, ports, plan) {
	const ctx = ctx_of(cfg, ports), v = W.validate_plan(plan, ctx);

	eq(v.errors, []);

	const ops = W.plan_ops(plan, ctx);

	for (let i = 0; i < length(ops); i += L.MAX_OPS)
		eq(L.validate_ops(slice(ops, i, i + L.MAX_OPS), 'x'), null, 'accepted by safe apply');

	return apply_ops(cfg, ops);
}

test('Realtek: the bridge is the one Home is on, every port reads as Home', () => {
	const cfg = realtek(52), ports = P.board_ports(board_of(52));

	eq(length(ports), 52);
	eq(P.bridge_name(cfg.network), 'switch');
	eq(S.roles_of(ports, cfg.network), all(52, 'lan'));
	eq(P.roles_of(ports, cfg.network), all(52, 'lan'), 'also outside switch mode');
	eq(P.bridge_name(stock_router().network), 'br-lan');
	eq(P.bridge_name({}), 'br-lan');
});

test('proposed: many ports, no WAN, no radio', () => {
	ok(S.proposed(board_of(8), {}));
	ok(S.proposed(board_of(8), null));
	ok(!S.proposed(board_of(2), {}), 'a two-port device is not a switch');
	ok(!S.proposed({ network: { ...board_of(8).network, wan: { device: 'wan' } } }, {}));
	ok(!S.proposed(board_of(8), stock_router().wireless));
	ok(!S.proposed(null, null));
});

test('setup on a 52-port Realtek switch: one bridge, the address stays in VLAN 1', () => {
	const cfg = realtek(52), ports = P.board_ports(board_of(52));
	const roles = all(52, 'lan', { lan1: 'trunk', lan2: 'guest', lan3: 'iot', lan4: 'off' });
	const on = run_plan(cfg, ports, switch_plan(roles));

	eq(S.roles_of(ports, on.network), roles);
	eq(length(filter(values(on.network), (s) => s.type == 'bridge')), 1, 'no second bridge');
	eq([on.network.lan.device, on.network.satellite.device], ['switch.1', 'switch.1']);
	eq([on.network.satellite.proto, on.network.lan.ipaddr], ['dhcp', '192.168.254.1/24']);
	eq(on.network.orbo_vlan_guest, { ...on.network.orbo_vlan_guest, device: 'switch', vlan: '40', ports: ['lan1:t', 'lan2:u*'] });
	eq(on.network.orbo_vlan_iot.ports, ['lan1:t', 'lan3:u*']);
	ok(!('lan2' in on.network.lan_vlan.ports) && !('lan4' in on.network.lan_vlan.ports) && 'lan52' in on.network.lan_vlan.ports);
	eq([on.network.guest, on.network.iot], [null, null], 'no address on the side networks');
	eq(on.network.orbo_port_lan4.enabled, '0');
	eq(M.role_of(on), 'switch');

	// The wizard again, and the same roles again: nothing to do.
	const d = W.defaults_of(on, ports, null);

	eq([d.internet.mode, d.ports.roles], ['switch', roles]);
	eq(d.lan.address, '192.168.1.1', 'the address for router mode');
	eq(set_roles(on, ports, roles), []);

	// Every port Home again.
	const back = apply_ops(on, set_roles(on, ports, all(52, 'lan')));

	eq(S.roles_of(ports, back.network), all(52, 'lan'));
	eq([back.network.lan.device, back.network.orbo_vlan_guest.ports, back.network.orbo_port_lan4], ['switch.1', null, null]);
});

test('Home on another VLAN: it keeps it', () => {
	const cfg = realtek(8), ports = P.board_ports(board_of(8));

	cfg.network.lan_vlan.vlan = '10';
	cfg.network.lan.device = 'switch.10';

	const roles = all(8, 'lan', { lan8: 'trunk', lan3: 'guest' });
	const on = apply_ops(cfg, set_roles(cfg, ports, roles));

	eq(S.roles_of(ports, on.network), roles);
	eq([on.network.lan.device, on.network.lan_vlan.vlan], ['switch.10', '10']);
	eq(on.network.orbo_vlan_lan, null);
});

test('a port set up by hand in another VLAN is left alone until its role changes', () => {
	const cfg = realtek(8), ports = P.board_ports(board_of(8));

	cfg.network.lan_vlan.ports = 'lan1 lan2 lan3 lan4 lan5 lan6 lan7';
	cfg.network.cams = { '.name': 'cams', '.type': 'bridge-vlan', '.index': 9, device: 'switch', vlan: '99', ports: ['lan8:u*', 'lan1:t'] };

	const on = apply_ops(cfg, set_roles(cfg, ports, all(8, 'lan', { lan1: 'trunk' })));

	eq(on.network.cams.ports, ['lan8:u*', 'lan1:t']);
	ok(!('lan8:u*' in on.network.lan_vlan.ports) && !('lan8' in on.network.lan_vlan.ports));

	const g = apply_ops(on, set_roles(on, ports, all(8, 'lan', { lan1: 'guest', lan8: 'guest' })));

	eq(g.network.cams.ports, null);
	eq(g.network.orbo_vlan_guest.ports, ['lan1:u*', 'lan8:u*']);
});

test('no VLAN filtering while every port is Home; the address follows when it comes', () => {
	const cfg = stock_router();
	const roles = { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };
	const on = run_plan(cfg, ROUTER_PORTS, switch_plan(roles));

	eq(filter(values(on.network), (s) => s['.type'] == 'bridge-vlan'), []);
	eq([on.network.lan.device, on.network.satellite.device], ['br-lan', 'br-lan']);
	eq(on.network.cfg030f15.ports, ['lan1', 'lan2', 'lan3', 'lan4', 'wan']);
	eq(on.dhcp.lan.ignore, '1');
	eq(on.network.wan.disabled, '1');

	const r2 = { ...roles, wan: 'trunk', lan4: 'guest' };
	const t = apply_ops(on, set_roles(on, ROUTER_PORTS, r2));

	eq(S.roles_of(ROUTER_PORTS, t.network), r2);
	eq([t.network.lan.device, t.network.satellite.device], ['br-lan.1', 'br-lan.1']);
	eq(t.network.guest, null, 'no DHCP server for guests here');
});

test('a router with Guest becomes a switch: no address, no DHCP there; router mode brings it back', () => {
	const r = stock_router(), b = U.builder(r);

	P.port_ops(b, ROUTER_PORTS, { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'guest' }, {});

	const cfg = apply_ops(r, b.ops());
	const roles = { wan: 'trunk', lan1: 'lan', lan2: 'iot', lan3: 'lan', lan4: 'guest' };
	const on = run_plan(cfg, ROUTER_PORTS, switch_plan(roles));

	eq(S.roles_of(ROUTER_PORTS, on.network), roles);
	eq([on.network.guest.proto, on.network.guest.ipaddr, on.dhcp.orbo_guest.ignore], ['none', null, '1']);
	eq(on.network.orbo_vlan_lan.ports, ['lan1:u*', 'lan3:u*', 'wan:u*'], 'Home ports carry no tags');

	const off = (() => {
		const x = U.builder(on);

		M.satellite_ops(x, false, { roles: S.roles_of(ROUTER_PORTS, on.network) });
		return apply_ops(on, x.ops());
	})();

	eq(M.role_of(off), 'off');
	eq([off.network.guest.proto, off.network.guest.ipaddr, off.dhcp.orbo_guest.ignore], ['static', '192.168.40.1/24', null]);
	eq([off.network.iot.ipaddr, off.network.iot.device], ['192.168.30.1/24', 'br-lan.30'], 'a network for the Smart home port');
	ok(off.dhcp.orbo_iot && off.firewall.orbo_iot);
	eq([off.network.lan.ipaddr, off.network.satellite], ['192.168.1.1/24', null]);
	eq(P.roles_of(ROUTER_PORTS, off.network), { wan: 'lan', lan1: 'lan', lan2: 'iot', lan3: 'lan', lan4: 'guest' });
	eq(off.network.orbo_vlan_guest.ports, ['lan4:u*'], 'the trunk tags are gone');
});

test('switch to access point: the trunk tags go', () => {
	const cfg = realtek(8), ports = P.board_ports(board_of(8));
	const on = run_plan(cfg, ports, switch_plan(all(8, 'lan', { lan8: 'trunk', lan2: 'guest' })));
	const p = switch_plan({});

	p.internet.mode = 'ap';
	p.ports.roles = all(8, 'lan');

	const ap = run_plan(on, ports, p);

	eq([M.role_of(ap), ap.network.orbo_vlan_guest.ports, ap.network.orbo_vlan_iot.ports], ['ap', null, null]);
	eq(P.roles_of(ports, ap.network), all(8, 'lan'));
});

test('checks: own port, uplink, no Home port left, no trunk, a WAN', () => {
	const ports = P.board_ports(board_of(5));
	const chk = (over, o) => S.check_roles(ports, all(5, 'lan', over), 'roles.', o);

	eq(chk({}, { request_port: 'lan1' }), { errors: [], warnings: [] });
	eq(chk({ lan1: 'trunk' }, { request_port: 'lan1' }), { errors: [], warnings: [] }, 'a trunk still brings Home');
	eq(chk({ lan1: 'off' }, { request_port: 'lan1' }).errors, [{ field: 'roles.lan1', code: 'request-port' }]);
	eq(chk({ lan1: 'guest', lan5: 'trunk' }, { request_port: 'lan1' }), { errors: [], warnings: [{ field: 'roles.lan1', code: 'request-port' }] });
	eq(chk({ lan2: 'off' }, { request_port: 'lan1', uplink: 'lan2' }).warnings, [{ field: 'roles.lan2', code: 'uplink-port' }]);
	eq(chk({ lan3: 'iot' }).warnings, [{ field: 'roles', code: 'no-trunk' }]);
	eq(chk({ lan3: 'wan' }).errors, [{ field: 'roles.lan3', code: 'bad-value' }]);
	eq(chk({ lan9: 'lan' }).errors, [{ field: 'roles.lan9', code: 'not-found' }]);
	eq(S.check_roles(ports, all(5, 'guest'), 'roles.').errors, [{ field: 'roles', code: 'no-home' }]);
	eq(S.check_roles(ports, null, 'roles.').errors, [{ field: 'roles', code: 'required' }]);
	eq(S.check_roles(ports, { lan1: 'lan' }, 'roles.').errors[0], { field: 'roles.lan2', code: 'required' });
	eq(S.validate_roles(ports, all(5, 'lan', { lan1: 'off' }), { request_port: 'lan1' }), { roles: 'request-port' });
	eq(S.validate_roles(ports, all(5, 'lan'), {}), null);
	eq(P.validate_roles(ports, all(5, 'lan', { lan1: 'trunk' }), null, true), { 'roles.lan1': 'bad-value' }, 'no trunk outside switch mode');
});

test('plan: refused on the main router of satellites; the reconnect guide', () => {
	const cfg = realtek(8), ports = P.board_ports(board_of(8));
	const plan = switch_plan(all(8, 'lan'));
	const v = W.validate_plan(plan, ctx_of(cfg, ports));
	const r = W.reconnect_of(plan, v.warnings, ctx_of(cfg, ports));

	eq([r.bridge, r.ap, r.switch, r.fallback], ['on', true, true, 'http://192.168.254.1:8888']);
	cfg.orbo.mesh = { '.name': 'mesh', '.type': 'mesh', role: 'main' };
	eq(map(W.validate_plan(plan, ctx_of(cfg, ports)).errors, (e) => [e.field, e.code]), [['internet.switch.role', 'not-allowed']]);
	eq(W.steps_of([], true), ['welcome', 'admin', 'ports', 'system', 'review']);
	eq(W.steps_of([{ radio: 'radio0', band: '2g' }], true), ['welcome', 'admin', 'ports', 'wifi', 'system', 'review']);
});

test('the main router port, and who asks, on a big-endian CPU with the bridge `switch`', () => {
	const ports = P.board_ports(board_of(8));
	const fdb = (mac, port) => join('', map(split(mac, ':'), (b) => chr(hex(b)))) + chr(port, 0, 0, 0, 0, 0, 0, 0, 0, 0);
	const files = {
		'/proc/self/exe': '\x7fELF\x01\x02',
		'/sys/class/net/switch/brif/lan1/port_no': '0x1\n',
		'/sys/class/net/switch/brif/lan8/port_no': '0x8\n',
		'/sys/class/net/switch/brforward': fdb('aa:00:00:00:00:01', 8) + fdb('aa:00:00:00:00:02', 1),
		'/proc/net/arp': 'IP address HW type Flags HW address Mask Device\n' +
			'192.168.1.1 0x1 0x2 aa:00:00:00:00:01 * switch.1\n192.168.1.50 0x1 0x2 aa:00:00:00:00:02 * switch.1\n',
		'/proc/net/tcp': '  sl\n   0: C0A80109:22B8 C0A80132:D431 01 00000000:00000000 00:00000000 00000000 0 0 77 1\n',
	};
	const read = (listen) => P.live(ports, (p) => files[p], (d) => d == '/sys/class/net/switch/brif' ? ['lan1', 'lan8'] : null, [8888], 'switch');
	const seen = read();

	eq(seen.here, 'lan1');
	eq(S.uplink_of(ports, seen, '192.168.1.1', 'switch'), 'lan8');
	eq([S.uplink_of(ports, seen, null, 'switch'), S.uplink_of(ports, seen, '10.0.0.1', 'switch')], [null, null]);

	files['/proc/self/exe'] = '\x7fELF\x01\x01';
	files['/proc/net/tcp'] = '  sl\n   0: 0901A8C0:22B8 3201A8C0:D431 01 00000000:00000000 00:00000000 00000000 0 0 77 1\n';
	eq(read().here, 'lan1', 'little-endian');
});

test('port_info: counters', () => {
	const i = P.port_info({ device: 'lan1', label: 'LAN 1', index: 0, suggested: 'lan' }, 'trunk', { carrier: '1', speed: '1000', duplex: 'full', rx_bytes: '123\n', tx_bytes: '0\n' }, [], {}, null);

	eq([i.role, i.rx_bytes, i.tx_bytes], ['trunk', 123, 0]);
});

done();
