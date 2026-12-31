// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of port roles (router/lib/orbo/ports.uc): board layouts, roles ↔ UCI round trips on
// several boards (QEMU armsr, a 6-port dual-WAN router, an RBS350-like 2-port board, a default
// 5-port DSA router), validation and the "You are here" heuristic.

'use strict';

import { test, eq, ok, done } from 't';
import * as P from 'orbo.ports';
import * as L from 'orbo.safeapply';

function clone(v) {
	return json(sprintf('%J', v));
}

/** UCI configs from [type, name|null, values] rows, like rpcd `uci get` values. */
function config(rows) {
	const out = {};
	let i = 0, anon = 0;

	for (let r in rows) {
		const name = r[1] ?? sprintf('cfg%02x%04x', i, ++anon);

		out[name] = { '.anonymous': r[1] == null, '.type': r[0], '.name': name, '.index': i++, ...r[2] };
	}

	return out;
}

/** Applies ChangeOps like rpcd would (set / add / delete, delete with options). */
let added = 0;

function apply(cfgs, ops) {
	const c = clone(cfgs);

	for (let op in ops) {
		const cfg = c[op.config] ??= {};
		let idx = 0;

		for (let n, s in cfg)
			idx = max(idx, s['.index'] + 1);

		switch (op.op) {
		case 'set':
			if (!cfg[op.section])
				die(`set on missing ${op.config}.${op.section}`);

			for (let k, v in op.values)
				cfg[op.section][k] = v;

			break;

		case 'add': {
			const name = op.name ?? sprintf('cfgadd%04x', ++added);

			if (cfg[name])
				die(`add of existing ${op.config}.${name}`);

			cfg[name] = { '.anonymous': op.name == null, '.type': op.type, '.name': name, '.index': idx, ...(op.values ?? {}) };
			break;
		}

		case 'delete':
			if (!cfg[op.section])
				die(`delete on missing ${op.config}.${op.section}`);

			if (op.options)
				for (let o in op.options)
					delete cfg[op.section][o];
			else
				delete cfg[op.section];

			break;

		default:
			die(`unexpected op ${op.op}`);
		}
	}

	return c;
}

/** Ops must pass orbo.apply's own validation (shape, then section existence replayed in order). */
function stageable(cfgs, ops) {
	if (!length(ops))
		return true;

	const existing = {};

	for (let c in L.configs_of(ops))
		existing[c] = keys(cfgs[c] ?? {});

	return eq([L.validate_ops(ops, P.LABEL), L.validate_against(ops, existing)], [null, null], 'stageable');
}

const FIREWALL = config([
	['defaults', null, { input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' }],
	['zone', null, { name: 'lan', network: ['lan'], input: 'ACCEPT', output: 'ACCEPT', forward: 'ACCEPT' }],
	['zone', null, { name: 'wan', network: ['wan', 'wan6'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1' }],
	['forwarding', null, { src: 'lan', dest: 'wan' }],
	['rule', null, { name: 'Allow-DHCP-Renew', src: 'wan', proto: 'udp', dest_port: '68', target: 'ACCEPT', family: 'ipv4' }],
]);

const DHCP = config([
	['dnsmasq', null, { domainneeded: '1', leasefile: '/tmp/dhcp.leases' }],
	['dhcp', 'lan', { interface: 'lan', start: '100', limit: '150', leasetime: '12h' }],
	['dhcp', 'wan', { interface: 'wan', ignore: '1' }],
]);

/** What config_generate writes for a board (no VLANs). */
function stock(lan_ports, wan) {
	const rows = [
		['interface', 'loopback', { device: 'lo', proto: 'static', ipaddr: '127.0.0.1', netmask: '255.0.0.0' }],
		['globals', 'globals', { ula_prefix: 'fd12:3456:789a::/48' }],
		['device', null, { name: 'br-lan', type: 'bridge', ports: lan_ports }],
		['interface', 'lan', { device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0', ip6assign: '60' }],
	];

	if (wan) {
		push(rows, ['interface', 'wan', { device: wan, proto: 'dhcp' }]);
		push(rows, ['interface', 'wan6', { device: wan, proto: 'dhcpv6' }]);
	}

	return { network: config(rows), dhcp: clone(DHCP), firewall: clone(FIREWALL) };
}

const BOARDS = {
	// QEMU armsr/armv8 (tests/integration): two virtio NICs.
	armsr: {
		board: { model: { id: 'qemu-virt', name: 'QEMU' }, network: { lan: { ports: ['eth0'], protocol: 'static' }, wan: { device: 'eth1', protocol: 'dhcp' } } },
		cfg: stock(['eth0'], 'eth1'),
	},
	// The demo "Orbo Home": 6 DSA ports, dual WAN (wan2 on lan1), IoT and guest on their VLANs.
	home: {
		board: { network: { lan: { ports: ['lan1', 'lan2', 'lan3', 'lan4', 'lan5'], protocol: 'static' }, wan: { device: 'wan', protocol: 'dhcp' } } },
		cfg: {
			network: config([
				['interface', 'loopback', { device: 'lo', proto: 'static', ipaddr: '127.0.0.1', netmask: '255.0.0.0' }],
				['device', null, { name: 'br-lan', type: 'bridge', ports: ['lan2', 'lan3', 'lan4', 'lan5'] }],
				['bridge-vlan', null, { device: 'br-lan', vlan: '1', ports: ['lan2:u*', 'lan3:u*'] }],
				['bridge-vlan', null, { device: 'br-lan', vlan: '30', ports: ['lan4:u*'] }],
				['bridge-vlan', null, { device: 'br-lan', vlan: '40', ports: ['lan5:u*'] }],
				['interface', 'lan', { device: 'br-lan.1', proto: 'static', ipaddr: '192.168.1.1/24', ip6assign: '64' }],
				['interface', 'iot', { device: 'br-lan.30', proto: 'static', ipaddr: '192.168.30.1/24' }],
				['interface', 'guest', { device: 'br-lan.40', proto: 'static', ipaddr: '192.168.40.1/24' }],
				['interface', 'wan', { device: 'wan', proto: 'dhcp', metric: '10' }],
				['interface', 'wan6', { device: 'wan', proto: 'dhcpv6' }],
				['interface', 'wan2', { device: 'lan1', proto: 'dhcp', metric: '20' }],
			]),
			dhcp: clone(DHCP),
			firewall: clone(FIREWALL),
		},
	},
	// Netgear RBS350-like (IPQ6018): two ports lan1/lan2, no WAN in board.json.
	rbs350: {
		board: { model: { id: 'netgear,rbs350', name: 'Netgear RBS350' }, network: { lan: { ports: ['lan1', 'lan2'], protocol: 'static' } } },
		cfg: stock(['lan1', 'lan2'], null),
	},
	// armsr with `lan` on eth0 itself, no bridge (older config_generate).
	unbridged: {
		board: { network: { lan: { device: 'eth0', protocol: 'static' }, wan: { device: 'eth1', protocol: 'dhcp' } } },
		cfg: {
			network: config([
				['interface', 'loopback', { device: 'lo', proto: 'static' }],
				['interface', 'lan', { device: 'eth0', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0' }],
				['interface', 'wan', { device: 'eth1', proto: 'dhcp' }],
				['interface', 'wan6', { device: 'eth1', proto: 'dhcpv6' }],
			]),
			dhcp: clone(DHCP),
			firewall: clone(FIREWALL),
		},
	},
	// A stock 5-port DSA router.
	dsa5: {
		board: { network: { lan: { ports: ['lan1', 'lan2', 'lan3', 'lan4'], protocol: 'static' }, wan: { device: 'wan', protocol: 'dhcp' } } },
		cfg: stock(['lan1', 'lan2', 'lan3', 'lan4'], 'wan'),
	},
};

/* ── board layout ────────────────────────────────────────────────────── */

test('board_ports: WAN first, then LAN in board order; suggested roles', () => {
	eq(P.board_ports(BOARDS.home.board), [
		{ device: 'wan', label: 'WAN', index: 0, suggested: 'wan' },
		{ device: 'lan1', label: 'LAN 1', index: 1, suggested: 'lan' },
		{ device: 'lan2', label: 'LAN 2', index: 2, suggested: 'lan' },
		{ device: 'lan3', label: 'LAN 3', index: 3, suggested: 'lan' },
		{ device: 'lan4', label: 'LAN 4', index: 4, suggested: 'lan' },
		{ device: 'lan5', label: 'LAN 5', index: 5, suggested: 'lan' },
	]);
	eq(P.board_ports(BOARDS.armsr.board), [
		{ device: 'eth1', label: 'eth1', index: 0, suggested: 'wan' },
		{ device: 'eth0', label: 'eth0', index: 1, suggested: 'lan' },
	]);
	// No WAN on the board: the first port is suggested as WAN.
	eq(map(P.board_ports(BOARDS.rbs350.board), (p) => [p.device, p.label, p.suggested]), [['lan1', 'LAN 1', 'wan'], ['lan2', 'LAN 2', 'lan']]);
	// Single port, older `device`/`ifname` forms, missing board.
	eq(map(P.board_ports({ network: { lan: { device: 'eth0' } } }), (p) => [p.device, p.suggested]), [['eth0', 'lan']]);
	eq(map(P.board_ports({ network: { lan: { ifname: 'eth0 eth1' }, wan: { ifname: 'eth2' } } }), (p) => p.device), ['eth2', 'eth0', 'eth1']);
	eq(P.board_ports(null), []);
});

test('with_names: labels and names from orbo.port_<device>', () => {
	const ports = P.with_names(P.board_ports(BOARDS.home.board), {
		port_wan: { '.type': 'port', label: '1', name: 'Fiber ONT' },
		port_lan2: { '.type': 'port', label: '3' },
	});

	eq([ports[0].label, ports[0].name, ports[2].label, ports[2].name, ports[1].label], ['1', 'Fiber ONT', '3', null, 'LAN 1']);
	eq(P.sid_of('lan-1.7'), 'lan_1_7');
});

test('ordered: orbo.main.port_order first, the rest in board order, index renumbered (#212)', () => {
	const base = P.board_ports(BOARDS.home.board);
	const devs = (o) => map(P.ordered(base, o), (p) => p.device);

	eq(devs(null), map(base, (p) => p.device), 'no orbo config: board order');
	eq(devs({ main: { '.type': 'orbo' } }), map(base, (p) => p.device));
	eq(devs({ main: { port_order: ['lan5', 'nope', 'lan5', 'wan'] } }), ['lan5', 'wan', 'lan1', 'lan2', 'lan3', 'lan4']);
	eq(devs({ main: { port_order: 'lan2 lan1' } }), ['lan2', 'lan1', 'wan', 'lan3', 'lan4', 'lan5'], 'a space-separated option');
	eq(map(P.ordered(base, { main: { port_order: ['lan5'] } }), (p) => p.index), [0, 1, 2, 3, 4, 5]);
	eq(P.ordered(base, { main: { port_order: ['lan5'] } })[0].label, 'LAN 5');
});

/* ── UCI → roles ─────────────────────────────────────────────────────── */

test('roles_of: stock configs and the demo home', () => {
	const r = (b) => P.roles_of(P.board_ports(BOARDS[b].board), BOARDS[b].cfg.network);

	eq(r('armsr'), { eth1: 'wan', eth0: 'lan' });
	eq(r('home'), { wan: 'wan', lan1: 'wan2', lan2: 'lan', lan3: 'lan', lan4: 'iot', lan5: 'guest' });
	eq(r('rbs350'), { lan1: 'lan', lan2: 'lan' });
	eq(r('dsa5'), { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' });
});

test('roles_of: unreadable ports are lan, disabled uplinks and devices are off', () => {
	const ports = P.board_ports(BOARDS.home.board);
	const net = clone(BOARDS.home.cfg.network);

	// lan3 tagged on two VLANs (a trunk built in LuCI), lan2 tagged only.
	for (let n, s in net)
		if (s['.type'] == 'bridge-vlan') {
			if (s.vlan == '30') s.ports = [...s.ports, 'lan3:t'];
			if (s.vlan == '40') s.ports = [...s.ports, 'lan3:t'];
			if (s.vlan == '1') s.ports = ['lan2:t', 'lan3:u*'];
		}

	net.wan2.disabled = '1';
	net.port_lan5 = { '.type': 'device', '.name': 'port_lan5', '.index': 99, name: 'lan5', enabled: '0' };

	eq(P.roles_of(ports, net), { wan: 'wan', lan1: 'off', lan2: 'lan', lan3: 'lan', lan4: 'iot', lan5: 'off' });

	// A VLAN device on the port (PPPoE on VLAN 7) still reads as that port.
	net.wan.device = 'lan1.7';
	eq(P.roles_of(ports, net).lan1, 'wan');
	eq(P.roles_of(ports, null), { wan: 'off', lan1: 'off', lan2: 'off', lan3: 'off', lan4: 'off', lan5: 'off' });
});

/* ── validation ──────────────────────────────────────────────────────── */

test('validate_roles', () => {
	const ports = P.board_ports(BOARDS.home.board);
	const good = { wan: 'wan', lan1: 'wan2', lan2: 'lan', lan3: 'lan', lan4: 'iot', lan5: 'guest' };

	eq(P.validate_roles(ports, good, 'lan2'), null);
	eq(P.validate_roles(ports, { ...good, lan9: 'lan', lan2: 'dmz' }, null), { 'roles.lan2': 'bad-value', 'roles.lan9': 'not-found' });
	eq(P.validate_roles(ports, { wan: 'wan' }, null), {
		'roles.lan1': 'required', 'roles.lan2': 'required', 'roles.lan3': 'required', 'roles.lan4': 'required', 'roles.lan5': 'required',
	});
	eq(P.validate_roles(ports, { ...good, wan: 'lan' }, null), { roles: 'no-wan' });
	eq(P.validate_roles(ports, { ...good, lan2: 'wan' }, null), { 'roles.lan2': 'too-many' });
	eq(P.validate_roles(ports, { ...good, lan2: 'off' }, 'lan2'), { roles: 'request-port' });
	eq(P.validate_roles(ports, { ...good, wan: 'off', lan2: 'off' }, 'lan2'), { roles: 'request-port' });
	eq(P.validate_roles(ports, { ...good, lan2: 'guest' }, 'lan2'), null, 'a warning in the wizard, fine for setRoles');
	eq(P.validate_roles(ports, 'wan', null), { roles: 'required' });
});

test('validate_roles: no wan port with a Wi-Fi uplink (repeater mode, #182)', () => {
	const ports = P.board_ports(BOARDS.home.board);
	const all_lan = { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'iot', lan5: 'guest' };

	eq(P.validate_roles(ports, all_lan, null), { roles: 'no-wan' });
	eq(P.validate_roles(ports, all_lan, null, true), null);
	eq(P.validate_roles(ports, { ...all_lan, lan2: 'off' }, 'lan2', true), { roles: 'request-port' }, 'the request-port guard stays');
	eq(P.validate_roles(ports, { ...all_lan, lan1: 'wan', lan2: 'wan' }, null, true), { 'roles.lan2': 'too-many' });
});

test('has_wwan: an enabled sta interface and network.wwan, committed or staged', () => {
	const net = config([['interface', 'wwan', { proto: 'dhcp', metric: '30' }]]);
	const wl = config([['wifi-iface', 'wwan', { device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Up' }]]);

	ok(P.has_wwan({ network: net, wireless: wl }));
	ok(!P.has_wwan({ network: net, wireless: null }), 'no wireless config');
	ok(!P.has_wwan({ network: {}, wireless: wl }), 'no network.wwan');
	ok(!P.has_wwan(null));

	const off = clone(wl);

	off.wwan.disabled = '1';
	ok(!P.has_wwan({ network: net, wireless: off }), 'sta disabled');

	const ap = clone(wl);

	ap.wwan.mode = 'ap';
	ok(!P.has_wwan({ network: net, wireless: ap }), 'not a client');

	const ndis = clone(net);

	ndis.wwan.disabled = '1';
	ok(!P.has_wwan({ network: ndis, wireless: wl }), 'network.wwan disabled');
});

test('wired_uplink: a wan/wan2 port, or a 4G uplink that is not on a port', () => {
	const ports = P.board_ports(BOARDS.dsa5.board), net = BOARDS.dsa5.cfg.network;
	const lan = { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };

	ok(P.wired_uplink(ports, net, { ...lan, wan: 'wan' }));
	ok(P.wired_uplink(ports, net, { ...lan, lan2: 'wan2' }));
	ok(!P.wired_uplink(ports, net, lan));

	const modem = clone(net);

	modem.wan2 = { '.type': 'interface', '.name': 'wan2', proto: 'modemmanager', device: '/sys/devices/usb1/1-1' };
	ok(P.wired_uplink(ports, modem, lan), 'a 4G modem stays');
	modem.wan2.disabled = '1';
	ok(!P.wired_uplink(ports, modem, lan), 'unless it is disabled');
});

/* ── roles → UCI ─────────────────────────────────────────────────────── */

function staged(b, roles) {
	const ports = P.board_ports(BOARDS[b].board), cfg = BOARDS[b].cfg;
	const ops = P.role_ops(ports, cfg, roles);

	stageable(cfg, ops);

	const after = apply(cfg, ops);

	eq(P.roles_of(ports, after.network), roles, `${b} round trip`);
	eq(P.role_ops(ports, after, roles), [], `${b} idempotent`);

	return { ops, after };
}

test('role_ops: same roles, no ops', () => {
	for (let b, x in BOARDS) {
		const ports = P.board_ports(x.board);

		eq(P.role_ops(ports, x.cfg, P.roles_of(ports, x.cfg.network)), [], b);
	}
});

test('role_ops: guest on a stock config turns on VLANs', () => {
	const r = staged('dsa5', { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'iot', lan4: 'guest' });
	const n = r.after.network;
	const br = filter(values(n), (s) => s.name == 'br-lan')[0];

	eq(br.ports, ['lan1', 'lan2', 'lan3', 'lan4'], 'bridge members unchanged');
	eq([n.orbo_vlan_lan.vlan, n.orbo_vlan_lan.ports], ['1', ['lan1:u*', 'lan2:u*']]);
	eq([n.orbo_vlan_iot.vlan, n.orbo_vlan_iot.ports], ['30', ['lan3:u*']]);
	eq([n.orbo_vlan_guest.vlan, n.orbo_vlan_guest.ports], ['40', ['lan4:u*']]);
	eq(n.lan.device, 'br-lan.1', 'lan moves to VLAN 1');
	eq([n.guest.device, n.guest.proto, n.guest.ipaddr], ['br-lan.40', 'static', '192.168.40.1/24']);
	eq([n.iot.device, n.iot.ipaddr], ['br-lan.30', '192.168.30.1/24']);

	const d = r.after.dhcp, f = r.after.firewall;

	eq([d.orbo_guest.interface, d.orbo_guest.start, d.orbo_guest.limit, d.orbo_iot.interface], ['guest', '100', '150', 'iot']);
	eq([f.orbo_guest.name, f.orbo_guest.network, f.orbo_guest.input, f.orbo_guest.forward], ['guest', ['guest'], 'REJECT', 'REJECT']);
	eq([f.orbo_guest_wan.src, f.orbo_guest_wan.dest], ['guest', 'wan']);
	eq([f.orbo_guest_dns.dest_port, f.orbo_guest_dns.target, f.orbo_guest_dhcp.dest_port], ['53', 'ACCEPT', '67']);
	eq([f.orbo_iot.name, f.orbo_iot_wan.dest], ['iot', 'wan']);
	eq(filter(r.ops, (o) => o.config == 'firewall' && o.op != 'add'), [], 'firewall: only additions');
});

test('role_ops: any port can become WAN', () => {
	for (let b in ['armsr', 'home', 'rbs350', 'dsa5']) {
		const ports = P.board_ports(BOARDS[b].board);

		for (let w in ports) {
			const roles = {};

			for (let p in ports)
				roles[p.device] = p.device == w.device ? 'wan' : 'lan';

			const r = staged(b, roles);

			eq(r.after.network.wan.device, w.device, `${b}: ${w.device} is WAN`);
			eq(r.after.network.wan.disabled, null);
		}
	}
});

test('role_ops: RBS350 gets a WAN interface', () => {
	const r = staged('rbs350', { lan1: 'wan', lan2: 'lan' });

	eq(r.ops, [
		{ op: 'set', config: 'network', section: 'cfg020001', values: { ports: ['lan2'] } },
		{ op: 'add', config: 'network', type: 'interface', values: { device: 'lan1', proto: 'dhcp' }, name: 'wan' },
	]);
});

test('role_ops: moving WAN keeps its VLAN, wan6 follows, wan2 joins the wan zone', () => {
	const cfg = clone(BOARDS.dsa5.cfg);

	cfg.network.wan.device = 'wan.7';
	cfg.network.wan6.device = 'wan.7';

	const ports = P.board_ports(BOARDS.dsa5.board);
	const roles = { wan: 'wan2', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'wan' };
	const after = apply(cfg, P.role_ops(ports, cfg, roles));

	eq([after.network.wan.device, after.network.wan6.device], ['lan4.7', 'lan4.7']);
	eq([after.network.wan2.device, after.network.wan2.proto, after.network.wan2.metric], ['wan', 'dhcp', '20']);
	eq(filter(values(after.firewall), (s) => s.name == 'wan')[0].network, ['wan', 'wan6', 'wan2']);
	eq(P.roles_of(ports, after.network), roles);

	// Dropping wan2 disables it (the wizard and mwan3 keep their settings).
	const back = { wan: 'off', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'wan' };
	const after2 = apply(after, P.role_ops(ports, after, back));

	eq(after2.network.wan2.disabled, '1');
	eq(P.roles_of(ports, after2.network), back);
});

test('role_ops: repeater mode, every port LAN; wan6 follows wan through @wan', () => {
	const r = staged('dsa5', { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' });
	const n = r.after.network;
	const br = filter(values(n), (s) => s.name == 'br-lan')[0];

	eq(br.ports, ['lan1', 'lan2', 'lan3', 'lan4', 'wan'], 'the Internet port joins the bridge');
	eq([n.wan.disabled, n.wan6.device, n.wan6.disabled], ['1', '@wan', null]);

	// A port gets the Internet role back: wan comes back, wan6 stays on the alias.
	const ports = P.board_ports(BOARDS.dsa5.board);
	const roles = { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'wan' };
	const ops = P.role_ops(ports, r.after, roles);

	stageable(r.after, ops);

	const back = apply(r.after, ops);

	eq([back.network.wan.device, back.network.wan.disabled, back.network.wan6.device], ['lan4', null, '@wan']);
	eq(P.roles_of(ports, back.network), roles);

	// wan6 on another device (set up by hand) is left alone.
	const cfg = clone(BOARDS.dsa5.cfg);

	cfg.network.wan6.device = 'lan4';
	eq(apply(cfg, P.role_ops(ports, cfg, { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' })).network.wan6.device, 'lan4');
});

test('role_ops: off and back', () => {
	const r = staged('armsr', { eth1: 'wan', eth0: 'off' });

	eq(r.after.network.orbo_port_eth0, { '.anonymous': false, '.type': 'device', '.name': 'orbo_port_eth0', '.index': 6, name: 'eth0', enabled: '0' });

	const ports = P.board_ports(BOARDS.armsr.board);
	const ops = P.role_ops(ports, r.after, { eth1: 'wan', eth0: 'lan' });

	eq(filter(ops, (o) => o.op == 'delete'), [{ op: 'delete', config: 'network', section: 'orbo_port_eth0' }]);

	const back = apply(r.after, ops);

	eq(P.roles_of(ports, back.network), { eth1: 'wan', eth0: 'lan' });
	eq(filter(values(back.network), (s) => s.name == 'br-lan')[0].ports, ['eth0']);

	// A device section the user made keeps its other options; only `enabled` goes.
	const own = clone(BOARDS.armsr.cfg);

	own.network.dev_eth0 = { '.type': 'device', '.name': 'dev_eth0', '.index': 50, name: 'eth0', mtu: '1500', enabled: '0' };
	eq(P.role_ops(ports, own, { eth1: 'wan', eth0: 'lan' }), [{ op: 'delete', config: 'network', section: 'dev_eth0', options: ['enabled'] }]);
});

test('role_ops: unchanged unreadable ports keep their config', () => {
	const cfg = clone(BOARDS.home.cfg);

	for (let n, s in cfg.network)
		if (s['.type'] == 'bridge-vlan' && s.vlan == '30')
			s.ports = ['lan4:u*', 'lan3:t'];

	const ports = P.board_ports(BOARDS.home.board);
	const roles = P.roles_of(ports, cfg.network);

	eq(roles.lan3, 'lan');
	roles.lan5 = 'iot';

	const after = apply(cfg, P.role_ops(ports, cfg, roles));
	const v30 = filter(values(after.network), (s) => s.vlan == '30')[0];

	eq(v30.ports, ['lan4:u*', 'lan3:t', 'lan5:u*'], 'lan3 still tagged on 30');
	eq(P.roles_of(ports, after.network), roles);
});

test('role_ops: demo home to suggested and back', () => {
	const home = { wan: 'wan', lan1: 'wan2', lan2: 'lan', lan3: 'lan', lan4: 'iot', lan5: 'guest' };
	const sugg = P.suggested_of(P.board_ports(BOARDS.home.board));
	const a = staged('home', sugg);
	const ports = P.board_ports(BOARDS.home.board);
	const b = apply(a.after, P.role_ops(ports, a.after, home));

	eq(P.roles_of(ports, b.network), home);
	eq(b.network.wan2.disabled, null, 'wan2 enabled again');
	eq(filter(values(b.network), (s) => s.vlan == '40')[0].ports, ['lan5:u*']);
	eq(map(filter(values(b.firewall), (s) => s['.type'] == 'zone'), (z) => z.name), ['lan', 'wan', 'iot', 'guest'], 'guest and iot zones added');

	// Once they exist, going away and coming back adds nothing to the firewall.
	const c = apply(b, P.role_ops(ports, b, sugg));
	const ops = P.role_ops(ports, c, home);

	eq(filter(ops, (o) => o.config != 'network'), [], 'no dhcp/firewall ops the second time');
});

/** Deterministic pseudo-random role assignments, always valid (one wan, at most one wan2). */
function lcg(seed) {
	let x = seed;

	return (n) => {
		x = (x * 1103515245 + 12345) % 2147483648;
		return x % n;
	};
}

test('round trip: 150 random role changes per board, chained', () => {
	for (let b, x in BOARDS) {
		const ports = P.board_ports(x.board), rnd = lcg(length(b) * 7919);
		let cfg = x.cfg, bad = 0;

		for (let i = 0; i < 150; i++) {
			const roles = {}, n = length(ports);
			const w = rnd(n), w2 = n > 1 && rnd(2) ? rnd(n) : -1;

			for (let j = 0; j < n; j++)
				roles[ports[j].device] = j == w ? 'wan' : j == w2 ? 'wan2' : ['lan', 'lan', 'guest', 'iot', 'off'][rnd(5)];

			if (P.validate_roles(ports, roles, null))
				die(`generator made invalid roles ${roles}`);

			const ops = P.role_ops(ports, cfg, roles);

			if (!stageable(cfg, ops))
				bad++;

			cfg = apply(cfg, ops);

			if (!eq(P.roles_of(ports, cfg.network), roles, `${b} step ${i}`) || !eq(P.role_ops(ports, cfg, roles), [], `${b} step ${i} idempotent`))
				bad++;

			if (bad)
				break;
		}

		ok(!bad, `${b}: all round trips`);

		// Firewall zones are created once however often guest/iot come and go.
		eq(length(filter(values(cfg.firewall), (s) => s['.type'] == 'zone' && s.name == 'guest')) <= 1, true, `${b}: one guest zone`);
	}
});

/* ── "You are here" ──────────────────────────────────────────────────── */

const TCP = join('\n', [
	'  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
	'   0: 00000000:22B8 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1001 1 0000000000000000 100 0 0 10 0',
	'   1: 0101A8C0:22B8 6401A8C0:C350 01 00000000:00000000 00:00000000 00000000     0        0 2001 1 0000000000000000 20 4 30 10 -1',
	'   2: 0101A8C0:22B9 6501A8C0:C351 01 00000000:00000000 00:00000000 00000000     0        0 2005 1 0000000000000000 20 4 30 10 -1',
	'   3: 0101A8C0:0016 6601A8C0:C352 01 00000000:00000000 00:00000000 00000000     0        0 2009 1 0000000000000000 20 4 30 10 -1',
	'   4: 0100007F:22B8 0100007F:C353 01 00000000:00000000 00:00000000 00000000     0        0 2010 1 0000000000000000 20 4 30 10 -1',
	'',
]);

const TCP6 = join('\n', [
	'  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
	// ::ffff:192.168.1.103 → port 8888
	'   0: 0000000000000000FFFF00000101A8C0:22B8 0000000000000000FFFF00006701A8C0:D000 01 00000000:00000000 00:00000000 00000000     0        0 3001 1',
	// fe80::5054:ff:fe12:3456 (EUI-64 of 52:54:00:12:34:56) → port 8889
	'   1: 000080FE000000000000000001000000:22B9 000080FE00000000FF005450563412FE:D001 01 00000000:00000000 00:00000000 00000000     0        0 3002 1',
	'',
]);

test('role_ops: a new LAN port carries what every LAN port shares with access points (#353)', () => {
	const ports = P.board_ports(BOARDS.home.board), cfgs = clone(BOARDS.home.cfg);
	const vlan = (c, vid) => filter(values(c.network), (s) => s['.type'] == 'bridge-vlan' && s.vlan == vid)[0];
	const entries = (c, vid, dev) => filter(vlan(c, vid).ports ?? [], (e) => split(e, ':')[0] == dev);
	const roles = P.roles_of(ports, cfgs.network);

	// Shared on one LAN port only: the port joining the LAN gets nothing.
	push(vlan(cfgs, '40').ports, 'lan2:t');
	eq(P.roles_of(ports, cfgs.network), roles, 'a tagged port still reads as lan');
	eq(entries(apply(cfgs, P.role_ops(ports, cfgs, { ...roles, lan4: 'lan' })), '40', 'lan4'), []);

	// On all of them: it gets the tag too, and loses it with the role.
	push(vlan(cfgs, '40').ports, 'lan3:t');

	const on = apply(cfgs, P.role_ops(ports, cfgs, { ...roles, lan4: 'lan' }));

	eq([entries(on, '1', 'lan4'), entries(on, '30', 'lan4'), entries(on, '40', 'lan4')], [['lan4:u*'], [], ['lan4:t']]);
	eq(P.roles_of(ports, on.network).lan4, 'lan');

	const off = apply(on, P.role_ops(ports, on, { ...P.roles_of(ports, on.network), lan4: 'iot' }));

	eq([entries(off, '1', 'lan4'), entries(off, '30', 'lan4'), entries(off, '40', 'lan4')], [[], ['lan4:u*'], []]);
});

test('role_ops: a port joins a side network that has its own bridge (#387)', () => {
	const ports = P.board_ports(BOARDS.home.board), cfgs = clone(BOARDS.home.cfg);
	const roles = P.roles_of(ports, cfgs.network);

	cfgs.network.orbo_br_guest = { '.type': 'device', '.name': 'orbo_br_guest', name: 'br-guest', type: 'bridge', bridge_empty: '1' };
	cfgs.network.guest = { '.type': 'interface', '.name': 'guest', device: 'br-guest', proto: 'static', ipaddr: '192.168.40.1/24' };

	const free = filter(keys(roles), (d) => roles[d] == 'lan')[0];
	const all_lan = apply(cfgs, P.role_ops(ports, cfgs, { ...roles, ...(length(filter(values(roles), (r) => r == 'guest')) ? { [filter(keys(roles), (d) => roles[d] == 'guest')[0]]: 'lan' } : {}) }));
	const on = apply(all_lan, P.role_ops(ports, all_lan, { ...P.roles_of(ports, all_lan.network), [free]: 'guest' }));

	eq(on.network.orbo_br_guest.ports, ['br-lan.40']);
	eq(on.network.guest.device, 'br-guest', 'the Wi-Fi keeps its bridge');
	eq(P.roles_of(ports, on.network)[free], 'guest');

	// A second port adds nothing more to the bridge.
	const other = filter(keys(roles), (d) => P.roles_of(ports, on.network)[d] == 'lan')[0];
	const two = apply(on, P.role_ops(ports, on, { ...P.roles_of(ports, on.network), [other]: 'guest' }));

	eq(two.network.orbo_br_guest.ports, ['br-lan.40']);
});

test('tcp_peers: established connections to Orbo ports only', () => {
	eq(P.tcp_peers(TCP, [8888, 8889]), [{ inode: 2001, ip: '192.168.1.100' }, { inode: 2005, ip: '192.168.1.101' }]);
	eq(P.tcp_peers(TCP6, [8888, 8889]), [
		{ inode: 3001, ip: '192.168.1.103' },
		{ inode: 3002, ip: 'fe80:0:0:0:5054:ff:fe12:3456', mac: '52:54:00:12:34:56' },
	]);
	eq(P.tcp_peers(null, [8888]), []);

	// A big-endian switch (#403): every 32-bit word the other way round, the ports as they are.
	const swap = (text) => join('\n', map(split(text, '\n'), (l) => {
		const f = split(l, ' ');

		return join(' ', map(f, (w) => {
			const m = match(w, /^([0-9A-F]{8}|[0-9A-F]{32})(:[0-9A-F]{4})$/);

			if (!m)
				return w;

			let out = '';

			for (let i = 0; i < length(m[1]); i += 8)
				for (let k in [6, 4, 2, 0])
					out += substr(m[1], i + k, 2);

			return out + m[2];
		}));
	}));

	ok(swap(TCP) != TCP);
	eq(P.tcp_peers(swap(TCP), [8888, 8889], true), P.tcp_peers(TCP, [8888, 8889]));
	eq(P.tcp_peers(swap(TCP6), [8888, 8889], true), P.tcp_peers(TCP6, [8888, 8889]));
});

const ARP = join('\n', [
	'IP address       HW type     Flags       HW address            Mask     Device',
	'192.168.1.100    0x1         0x2         AA:BB:CC:00:00:01     *        br-lan',
	'192.168.1.101    0x1         0x2         aa:bb:cc:00:00:02     *        br-lan.30',
	'192.168.1.104    0x1         0x0         00:00:00:00:00:00     *        br-lan',
	'203.0.113.1      0x1         0x2         aa:bb:cc:00:00:09     *        wan',
	'192.168.1.105    0x1         0x2         aa:bb:cc:00:00:05     *        phy0-ap0',
	'',
]);

/** One struct __fdb_entry. */
function fdb_entry(mac, port, local) {
	let s = '';

	for (let b in split(mac, ':'))
		s += chr(hex(b));

	return s + chr(port & 255) + chr(local ? 1 : 0) + chr(0, 0, 0, 0) + chr(port >> 8) + chr(0, 0, 0);
}

test('arp_parse, fdb_parse, fdb_by_dev', () => {
	const arp = P.arp_parse(ARP);

	eq(arp['192.168.1.100'], { mac: 'aa:bb:cc:00:00:01', dev: 'br-lan' });
	eq(arp['192.168.1.104'], null, 'incomplete entry skipped');

	const bytes = fdb_entry('aa:bb:cc:00:00:01', 2, false) + fdb_entry('aa:bb:cc:00:00:02', 3, false) +
		fdb_entry('e4:5f:01:a3:f0:10', 1, true) + fdb_entry('aa:bb:cc:00:00:03', 3, false) + fdb_entry('aa:bb:cc:00:00:03', 3, false) +
		fdb_entry('aa:bb:cc:00:00:07', 260, false);
	const fdb = P.fdb_parse(bytes);

	eq(length(fdb), 6);
	eq(fdb[2], { mac: 'e4:5f:01:a3:f0:10', port: 1, local: true });
	eq(fdb[5].port, 260);
	eq(P.fdb_by_dev(fdb, { '1': 'lan1', '2': 'lan2', '3': 'lan3', '260': 'phy0-ap0' }),
		{ lan2: ['aa:bb:cc:00:00:01'], lan3: ['aa:bb:cc:00:00:02', 'aa:bb:cc:00:00:03'], 'phy0-ap0': ['aa:bb:cc:00:00:07'] });
	eq(P.arp_by_dev(arp).wan, ['aa:bb:cc:00:00:09']);
});

test('request_port: neighbour → FDB → port, newest connection, null when unsure', () => {
	const ports = P.board_ports(BOARDS.home.board), arp = P.arp_parse(ARP);
	const behind = { lan2: ['aa:bb:cc:00:00:01'], lan3: ['aa:bb:cc:00:00:02'], 'phy0-ap0': ['aa:bb:cc:00:00:05'] };

	eq(P.request_port(ports, [{ ip: '192.168.1.100', inode: 1 }], arp, behind), 'lan2');
	eq(P.request_port(ports, [{ ip: '192.168.1.100', inode: 1 }, { ip: '192.168.1.101', inode: 5 }], arp, behind), 'lan3', 'newest wins');
	eq(P.request_port(ports, [{ ip: '192.168.1.100', inode: 9 }, { ip: '192.168.1.101', inode: 5 }], arp, behind), 'lan2');
	eq(P.request_port(ports, [{ ip: '192.168.1.105', inode: 1 }], arp, behind), null, 'Wi-Fi client: no port');
	eq(P.request_port(ports, [{ ip: '192.168.1.104', inode: 1 }], arp, behind), null, 'no neighbour entry');
	eq(P.request_port(ports, [{ ip: '192.168.1.99', inode: 1 }], arp, behind), null, 'unknown peer');
	eq(P.request_port(ports, [{ ip: '203.0.113.1', inode: 1 }], arp, behind), 'wan', 'non-bridged port: the neighbour device itself');
	eq(P.request_port(ports, [{ ip: 'fe80:0:0:0:5054:ff:fe12:3456', mac: 'aa:bb:cc:00:00:02', inode: 1 }], arp, behind), 'lan3', 'EUI-64 MAC');
	eq(P.request_port(ports, [], arp, behind), null);
});

test('port_info', () => {
	const p = { device: 'lan2', label: '3', index: 2, suggested: 'lan' };

	eq(P.port_info(p, 'lan', { carrier: '1\n', speed: '2500\n', duplex: 'full\n' }, ['aa:bb:cc:00:00:01'], { 'aa:bb:cc:00:00:01': 'nas' }, 'lan2'), {
		device: 'lan2', label: '3', index: 2, role: 'lan', suggested: 'lan', carrier: true, devices: 1, is_request_port: true,
		name: 'nas', speed: 2500, duplex: 'full',
	});
	eq(P.port_info(p, 'off', { carrier: '0\n', speed: '-1\n', duplex: 'unknown\n' }, [], {}, null), {
		device: 'lan2', label: '3', index: 2, role: 'off', suggested: 'lan', carrier: false, devices: 0, is_request_port: false,
	});
	eq(P.port_info({ ...p, name: 'NAS' }, 'lan', null, ['a', 'b'], { a: 'x' }, null).name, 'NAS');
	eq(P.port_info(p, 'lan', null, ['a', 'b'], { a: 'x' }, null).name, null, 'several devices: no host name');
	eq(P.leases_parse('1795350000 AA:BB:CC:00:00:01 192.168.1.100 nas 01:aa\n1795350000 aa:bb:cc:00:00:02 192.168.1.101 * *\n'),
		{ 'aa:bb:cc:00:00:01': 'nas' });
});

done();
