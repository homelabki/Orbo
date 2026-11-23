// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure wizard logic (router/lib/orbo/wizard.uc, ports.uc, uciops.uc): validation → WizardIssues on
// the right steps, plan → UCI ops on several plans (single WAN, dual WAN, mesh node, the QEMU
// image), round trips (defaults of the staged config stage nothing) and restore.

'use strict';

import { test, eq as eq_json, ok, done } from 't';
import * as W from 'orbo.wizard';
import * as P from 'orbo.ports';
import * as U from 'orbo.uciops';
import * as L from 'orbo.safeapply';
import * as F from 'wizardfx';

/** Objects compared with sorted keys (arrays keep their order). */
function canon(v) {
	if (type(v) == 'array')
		return map(v, canon);

	if (type(v) != 'object')
		return v;

	const out = {};

	for (let k in sort(keys(v)))
		out[k] = canon(v[k]);

	return out;
}

function eq(a, b, what) {
	return eq_json(canon(a), canon(b), what);
}

function errors(plan, ctx) {
	return W.validate_plan(plan, ctx).errors;
}

function codes(issues) {
	const out = {};

	for (let i in issues)
		out[i.field] = `${i.step}:${i.code}`;

	return out;
}

/** The ops are acceptable to orbo.apply stage (shape and sections). */
function stageable(ops, cfg) {
	return L.validate_ops(ops, W.LABEL) == null && L.validate_against(ops, U.existing_of(cfg, L.configs_of(ops))) == null;
}

const router = F.ctx_of(F.stock_router(), F.ROUTER_PORTS);

/* ── validation ──────────────────────────────────────────────────────── */

test('the demo plans are valid', () => {
	eq(errors(F.router_plan(), router), [], 'single WAN');
	eq(errors(F.dual_plan(), router), [], 'dual WAN');
	eq(errors(F.node_plan(), router), [], 'mesh node');
});

test('errors map to the step of their field', () => {
	const p = F.router_plan();

	p.admin.password = 'short';
	p.admin.ssh = { key_only: true, keys: ['ssh-rsa not-base64!'] };
	p.ports.roles.lan2 = 'bogus';
	p.ports.roles.lan9 = 'lan';
	p.internet.uplinks[0].proto = 'pppoe';
	p.lan.dhcp.end = '192.168.2.10';
	p.lan.dhcp.leasetime = 0;
	p.wifi.networks[0].key = 'short';
	p.wifi.networks[1].bands = ['6g'];
	p.system.hostname = 'not a name';
	p.system.zonename = 'Mars/Olympus';

	eq(codes(errors(p, router)), {
		'admin.password': 'admin:too-short',
		'admin.ssh.keys.0': 'admin:bad-key',
		'ports.roles.lan2': 'ports:bad-value',
		'ports.roles.lan9': 'ports:not-found',
		'internet.uplinks.0.pppoe.username': 'internet:required',
		'internet.uplinks.0.pppoe.password': 'internet:required',
		'lan.dhcp.end': 'lan:outside-subnet',
		'lan.dhcp.leasetime': 'lan:out-of-range',
		'wifi.networks.0.key': 'wifi:too-short',
		'wifi.networks.1.bands.0': 'wifi:no-radio',
		'system.hostname': 'system:bad-value',
		'system.zonename': 'system:not-found',
	});

	const e = filter(errors(p, router), (x) => x.field == 'lan.dhcp.end')[0];

	eq(e.params, { min: '192.168.1.1', max: '192.168.1.254' }, 'outside-subnet params');
});

test('admin: password required on a fresh install, never with a newline; key-only needs a key', () => {
	const p = F.router_plan();

	delete p.admin.password;
	eq(codes(errors(p, router)), {}, 'kept password when one is set');
	eq(codes(errors(p, F.ctx_of(F.stock_router(), F.ROUTER_PORTS, { password_set: false }))), { 'admin.password': 'admin:required' });

	p.admin.password = 'long enough\npassword';
	eq(codes(errors(p, router)), { 'admin.password': 'admin:bad-value' });

	p.admin.password = 'copper-lantern-river-42';
	p.admin.ssh = { key_only: true, keys: [] };
	eq(codes(errors(p, router)), { 'admin.ssh.keys': 'admin:no-key' });

	p.admin.ssh = { key_only: false, keys: [F.KEY + '\nssh-ed25519 AAAA evil'] };
	eq(codes(errors(p, router)), { 'admin.ssh.keys.0': 'admin:bad-key' }, 'one key per entry');
});

test('ports: no WAN, two ports on one uplink, the browser port', () => {
	const p = F.router_plan();

	p.ports.roles = { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };
	ok(codes(errors(p, router))['ports.roles'] == 'ports:no-wan', 'no-wan');

	p.ports.roles = { wan: 'wan', lan1: 'wan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };
	eq(codes(errors(p, router)), { 'ports.roles.lan1': 'ports:too-many' });

	const here = F.ctx_of(F.stock_router(), F.ROUTER_PORTS, { request_port: 'lan3' });

	p.ports.roles = { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'guest', lan4: 'lan' };

	const r = W.validate_plan(p, here);

	eq(codes(r.errors), {}, 'guest on the browser port is not blocking');
	eq(codes(r.warnings), { 'ports.roles.lan3': 'ports:request-port', 'wifi.networks.0.ssid': 'wifi:reconnect' });
	ok(W.reconnect_of(p, r.warnings, here)?.url == 'http://192.168.1.1:8888', 'reconnect url');

	p.ports.roles.lan3 = 'off';
	eq(codes(errors(p, here)), { 'ports.roles.lan3': 'ports:request-port' }, 'off on the browser port blocks');
});

test('internet: uplink count, dual members and tracking, wwan radio', () => {
	const p = F.dual_plan();

	p.internet.uplinks = [p.internet.uplinks[0]];
	p.internet.dual.members[1].weight = 0;
	p.internet.dual.track_ip = ['1.1.1.1', 'x'];
	p.internet.dual.interval = 99;

	eq(codes(errors(p, router)), {
		'internet.uplinks': 'internet:required',
		'internet.dual.members.1.interface': 'internet:not-found',
		'internet.dual.members.1.weight': 'internet:out-of-range',
		'internet.dual.members': 'internet:required',
		'internet.dual.track_ip.1': 'internet:bad-value',
		'internet.dual.interval': 'internet:out-of-range',
	});

	const w = F.router_plan();

	w.internet = { mode: 'wwan', uplinks: [], wwan: { radio: 'radio9', ssid: 'Cafe', hidden: false, encryption: 'psk2', backup: false } };
	w.ports.roles.wan = 'lan';
	eq(codes(errors(w, router)), { 'internet.wwan.radio': 'internet:no-radio', 'internet.wwan.key': 'internet:required' }, 'wwan needs no WAN port');

	const m = F.router_plan();

	m.internet.uplinks[0] = { interface: 'wan', proto: 'modem', modem: { device: '/sys/x', apn: 'internet' } };
	eq(codes(errors(m, router)), { 'internet.uplinks.0.proto': 'internet:no-modem' });
});

test('lan: router inside the pool, overlapping guest subnet, DoH needs https-dns-proxy', () => {
	const p = F.router_plan();

	p.lan.dhcp.start = '192.168.1.1';
	p.lan.guest = { address: '192.168.1.50', mask: 24 };
	p.lan.dns = { mode: 'encrypted' };

	eq(codes(errors(p, router)), { 'lan.dhcp.start': 'lan:overlap', 'lan.guest.address': 'lan:overlap' });
	eq(codes(errors(p, F.ctx_of(F.stock_router(), F.ROUTER_PORTS, { doh: false }))), {
		'lan.dhcp.start': 'lan:overlap', 'lan.guest.address': 'lan:overlap', 'lan.dns.mode': 'lan:not-found',
	});
});

test('reconnect: new LAN address and new home Wi-Fi', () => {
	const p = F.dual_plan();
	const r = W.validate_plan(p, router);

	eq(codes(r.warnings), { 'lan.address': 'lan:reconnect', 'wifi.networks.0.ssid': 'wifi:reconnect' });
	eq(W.reconnect_of(p, r.warnings, router), {
		url: 'http://10.0.0.1:8888', ssid: 'Orbo-Home', qr: 'WIFI:T:SAE;S:Orbo-Home;P:maple-harbor-7319;;',
	});
	eq(W.wifi_qr('a;b', 'psk2', 'k:1'), 'WIFI:T:WPA;S:a\\;b;P:k\\:1;;');
});

test('mesh node: ticket must match and be fresh', () => {
	const p = F.node_plan();

	p.mesh.ticket = 'other';
	eq(codes(errors(p, router)), { 'mesh.ticket': 'internet:rejected' });
	eq(codes(errors(F.node_plan(), F.ctx_of(F.stock_router(), F.ROUTER_PORTS, { now: F.TICKET.expires }))), { 'mesh.ticket': 'internet:expired' });
	eq(codes(errors(F.node_plan(), F.ctx_of(F.qemu(), F.QEMU_PORTS))), { 'mesh.backhaul': 'internet:no-radio' }, 'wireless backhaul needs a radio');
});

test('malformed plans never throw', () => {
	for (let p in [{}, { admin: 3, ports: [], internet: 'x', lan: null, wifi: { networks: [1, null] }, system: [], mesh: 'node' },
		{ admin: { ssh: { keys: 'x' } }, ports: { roles: 'x' }, internet: { mode: 'dual', uplinks: [7], dual: { members: 'x' } }, lan: { dhcp: 1, dns: 2 }, wifi: { networks: [{ bands: 'x', band_ssids: 3 }] }, system: {}, mesh: { mode: 'router' } }])
		ok(length(errors(p, router)) > 0, sprintf('%J', p));

	eq(codes(errors(null, router)), { plan: 'review:required' });
});

/* ── plan → ops ──────────────────────────────────────────────────────── */

test('single WAN on a stock router', () => {
	const cfg = F.stock_router();
	const ops = W.plan_ops(F.router_plan(), router);

	ok(stageable(ops, cfg), 'stageable');
	ok(length(ops) < L.MAX_OPS, 'one stage call');

	const after = F.apply_ops(cfg, ops);
	const net = after.network;

	// ports: lan4 is IoT → VLAN-filtering bridge, lan on br-lan.1
	eq(net.cfg030f15.ports, ['lan1', 'lan2', 'lan3', 'lan4'], 'bridge ports');
	eq(net.lan.device, 'br-lan.1');
	eq([net.orbo_vlan_lan.vlan, net.orbo_vlan_lan.ports], ['1', ['lan1:u*', 'lan2:u*', 'lan3:u*']]);
	eq([net.orbo_vlan_iot.vlan, net.orbo_vlan_iot.ports], ['30', ['lan4:u*']]);
	ok(net.orbo_vlan_guest == null, 'no guest port, no guest VLAN');
	eq([net.iot.device, net.iot.ipaddr], ['br-lan.30', '192.168.30.1/24']);
	eq([net.guest.device, net.guest.ipaddr, after.network.orbo_br_guest.bridge_empty], ['br-guest', '192.168.40.1/24', '1'], 'Wi-Fi-only guest network');
	eq([after.dhcp.orbo_guest.interface, after.dhcp.orbo_iot.start], ['guest', '100']);
	eq([after.firewall.orbo_iot.name, after.firewall.orbo_iot.input, after.firewall.orbo_iot_wan.dest], ['iot', 'REJECT', 'wan']);
	eq(after.firewall.orbo_guest_dns.dest_port, '53');

	// internet
	eq([net.wan.device, net.wan.proto, net.wan.metric, after.orbo.wan.name], ['wan', 'dhcp', '10', 'Fiber']);
	eq(after.mwan3, cfg.mwan3, 'single WAN leaves mwan3 alone');

	// lan: same address, new domain, provider DNS
	eq([net.lan.ipaddr, net.lan.netmask], ['192.168.1.1', '255.255.255.0'], 'unchanged address keeps its form');
	eq([after.dhcp.lan.start, after.dhcp.lan.limit, after.dhcp.lan.leasetime], ['100', '151', '12h']);
	eq([after.dhcp.cfg01411c.domain, after.dhcp.cfg01411c.local, after.dhcp.cfg01411c.noresolv], ['home.lan', '/home.lan/', null]);

	// wifi: home on both bands, guest on 2.4 GHz isolated, stock ifaces replaced, radios on
	const wl = after.wireless;

	ok(wl.default_radio0 == null && wl.default_radio1 == null, 'stock ifaces removed');
	eq([wl.home_2g.device, wl.home_2g.ssid, wl.home_2g.encryption, wl.home_2g.key, wl.home_2g.network], ['radio0', 'Orbo-Home', 'sae-mixed', 'maple-harbor-7319', 'lan']);
	eq([wl.home_5g.device, wl.guest_2g.isolate, wl.guest_2g.network], ['radio1', '1', 'guest']);
	ok(wl.guest_5g == null, 'guest only on 2.4 GHz');
	eq([wl.radio0.country, wl.radio0.disabled, wl.radio1.disabled], ['FR', null, null]);

	// system
	eq([after.system.cfg01e48a.hostname, after.system.cfg01e48a.zonename, after.system.cfg01e48a.timezone], ['orbo-home', 'Europe/Paris', 'CET-1CEST,M3.5.0,M10.5.0/3']);
	eq([after.orbo.main.update_check, after.orbo.main.theme], ['0', 'system']);

	// admin is not UCI
	ok(index(sprintf('%J', ops), 'copper-lantern') < 0, 'no password in the ops');
});

test('dual WAN: PPPoE VLAN, mwan3 failover, an off port, a guest port, new LAN', () => {
	const cfg = F.stock_router();
	const ops = W.plan_ops(F.dual_plan(), router);

	ok(stageable(ops, cfg), 'stageable');

	const after = F.apply_ops(cfg, ops);
	const net = after.network;

	eq(net.cfg030f15.ports, ['lan2', 'lan4'], 'uplink and off ports leave the bridge');
	eq(net.orbo_vlan_guest.ports, ['lan4:u*']);
	eq(net.guest.device, 'br-lan.40', 'guest on its VLAN');
	ok(after.network.orbo_br_guest == null, 'no empty guest bridge');
	eq([net.orbo_port_lan3.name, net.orbo_port_lan3.enabled], ['lan3', '0']);
	eq([net.wan2.device, net.wan2.proto, net.wan2.username, net.wan2.password, net.wan2.metric], ['lan1.835', 'pppoe', 'u@isp', 'secret', '20']);
	eq(after.firewall.cfg03dc81.network, ['wan', 'wan6', 'wan2'], 'wan2 in the wan zone');
	eq([net.lan.ipaddr, net.lan.netmask], ['10.0.0.1/24', null]);
	eq([after.dhcp.lan.start, after.dhcp.lan.limit, after.dhcp.lan.leasetime], ['100', '100', '24h']);
	eq([after.dhcp.cfg01411c.noresolv, after.dhcp.cfg01411c.server], ['1', ['9.9.9.9']]);

	const m = after.mwan3;

	eq([m.wan_m1_w3.metric, m.wan2_m2_w1.interface, m.wan2_m2_w1.weight], ['1', 'wan2', '1']);
	eq([m.wan.track_ip, m.wan.interval, m.wan.down, m.wan2.enabled], [['1.1.1.1', '9.9.9.9'], '5', '3', '1']);
	eq([m.failover.use_member, m.failover.last_resort, m.default_rule_v4.use_policy], [['wan_m1_w3', 'wan2_m2_w1'], 'unreachable', 'failover']);
	eq([after.orbo.wan2.name, after.wireless.guest_5g.ssid], ['Cable', 'Orbo-Guest']);
});

test('mesh node: 802.11s on 5 GHz, LAN as DHCP client, no DHCP server, no WAN', () => {
	const cfg = F.stock_router();
	const ops = W.plan_ops(F.node_plan(), router);

	ok(stageable(ops, cfg), 'stageable');

	const after = F.apply_ops(cfg, ops);

	eq([after.wireless.mesh0.device, after.wireless.mesh0.mode, after.wireless.mesh0.mesh_id, after.wireless.mesh0.encryption, after.wireless.mesh0.key],
		['radio1', 'mesh', 'orbo-mesh', 'sae', 'mesh-secret-1234']);
	eq([after.network.lan.proto, after.network.lan.ipaddr, after.dhcp.lan.ignore], ['dhcp', null, '1']);
	eq([after.network.wan.disabled, after.network.wan6.disabled], ['1', '1']);
	eq(after.wireless.home_5g.ssid, 'Orbo-Home', 'Wi-Fi from the ticket');
	eq(after.system.cfg01e48a.hostname, 'upstairs');

	const wired = F.node_plan();

	wired.mesh.backhaul = 'wired';
	eq(F.apply_ops(cfg, W.plan_ops(wired, router)).wireless.mesh0.disabled, '1', 'wired backhaul');
});

test('mesh node: roaming settings and the backhaul channel from the ticket', () => {
	const cfg = F.stock_router();
	const ops = W.plan_ops(F.node_plan(), router);

	ok(stageable(ops, cfg), 'stageable');

	const after = F.apply_ops(cfg, ops);
	const w = after.wireless;

	eq([w.radio1.channel, w.radio1.disabled, w.radio1.htmode], ['44', null, 'HE80'], 'backhaul radio on the main router channel, own htmode kept');
	eq(w.radio0.channel, '1', '2.4 GHz radio untouched');

	for (let name in ['home_2g', 'home_5g'])
		eq([w[name].ieee80211r, w[name].mobility_domain, w[name].ft_over_ds, w[name].ieee80211k, w[name].ieee80211v, w[name].bss_transition],
			['1', '4f57', '0', '1', '1', '1'], `802.11r/k/v on ${name}`);

	eq(after.usteer.cfg01fbc2, { '.name': 'cfg01fbc2', '.type': 'usteer', '.index': 0, '.anonymous': true,
		network: 'lan', syslog: '1', ipv6: '0', local_mode: '0', min_snr: '20', roam_scan_snr: '-65' }, 'usteer section updated in place');

	// The ticket's band picks the radio; `auto`, a band the node lacks or a wired backhaul leave the channel alone.
	const t = F.clone(F.TICKET);

	t.wifi.mesh = { band: '2g', channel: '6' };
	let a = F.apply_ops(cfg, W.plan_ops(F.node_plan(), F.ctx_of(cfg, F.ROUTER_PORTS, { ticket: t })));
	eq([a.wireless.mesh0.device, a.wireless.radio0.channel, a.wireless.radio1.channel], ['radio0', '6', '36'], '2.4 GHz backhaul');

	for (let m in [{ band: '5g', channel: 'auto' }, { band: '6g', channel: '37' }, { band: '5g', channel: '36; reboot' }, null]) {
		t.wifi.mesh = m;
		a = F.apply_ops(cfg, W.plan_ops(F.node_plan(), F.ctx_of(cfg, F.ROUTER_PORTS, { ticket: t })));
		eq([a.wireless.mesh0.device, a.wireless.radio1.channel], ['radio1', '36'], `channel kept for ${m}`);
	}

	t.wifi.mesh = { band: '5g', channel: 44 };
	eq(F.apply_ops(cfg, W.plan_ops(F.node_plan(), F.ctx_of(cfg, F.ROUTER_PORTS, { ticket: t }))).wireless.radio1.channel, '44', 'numeric channel');

	const wired = F.node_plan();

	wired.mesh.backhaul = 'wired';
	a = F.apply_ops(cfg, W.plan_ops(wired, router));
	eq([a.wireless.radio1.channel, a.wireless.home_5g.ieee80211r, a.usteer.cfg01fbc2.min_snr], ['36', '1', '20'], 'wired: roaming yes, channel no');
});

test('mesh node: roaming values from the ticket are filtered', () => {
	const t = F.clone(F.TICKET);

	t.wifi.roaming = {
		ap: { ieee80211r: '1', mobility_domain: 'ab\nreboot', macaddr: '00:11:22:33:44:55', ft_over_ds: 1 },
		usteer: { 'bad key': '1', 'node_up_script': ['a', 'b'], min_snr: 'x\ny', nested: { a: 1 }, roam_trigger_snr: '-70' },
	};

	const cfg = F.stock_router();
	const ctx = F.ctx_of(cfg, F.ROUTER_PORTS, { ticket: t });
	const ops = W.plan_ops(F.node_plan(), ctx);

	ok(stageable(ops, cfg), 'stageable');

	const a = F.apply_ops(cfg, ops);

	eq([a.wireless.home_5g.ieee80211r, a.wireless.home_5g.mobility_domain, a.wireless.home_5g.macaddr, a.wireless.home_5g.ft_over_ds], ['1', null, null, null]);
	eq([a.usteer.cfg01fbc2.node_up_script, a.usteer.cfg01fbc2.roam_trigger_snr, a.usteer.cfg01fbc2.min_snr, a.usteer.cfg01fbc2['bad key']],
		[['a', 'b'], '-70', null, null]);

	// No usteer section on the node: a named one is added. No roaming in the ticket: nothing staged.
	const bare = F.stock_router();

	delete bare.usteer;
	eq(F.find_op(W.plan_ops(F.node_plan(), F.ctx_of(bare, F.ROUTER_PORTS)), 'add', 'usteer', 'orbo')?.values?.min_snr, '20');

	delete t.wifi.roaming;
	eq(length(filter(W.plan_ops(F.node_plan(), F.ctx_of(cfg, F.ROUTER_PORTS, { ticket: t })), (o) => o.config == 'usteer')), 0);
});

test('QEMU image: one port per role and no Wi-Fi stages only the uplink, LAN and system', () => {
	for (let bridged in [true, false]) {
		const cfg = F.qemu(bridged);
		const ctx = F.ctx_of(cfg, F.QEMU_PORTS);
		const plan = W.defaults_of(cfg, F.QEMU_PORTS, { key_only: false, keys: [] });

		eq(plan.ports.roles, { eth1: 'wan', eth0: 'lan' });
		eq(plan.wifi.networks, []);
		eq(errors(plan, ctx), []);

		plan.system.hostname = 'orbo-ci';
		plan.lan.domain = 'ci.lan';

		const ops = W.plan_ops(plan, ctx);
		const touched = sort(uniq(map(ops, (o) => `${o.config}.${o.section ?? o.name}`)));

		eq(touched, ['dhcp.cfg01411c', 'network.wan', 'orbo.main', 'system.cfg01e48a'], `bridged ${bridged}: no port changes`);
	}
});

/* ── round trips ─────────────────────────────────────────────────────── */

test('defaults read the staged config back as a plan that stages nothing', () => {
	for (let name, plan in { router: F.router_plan(), dual: F.dual_plan() }) {
		const cfg = F.apply_ops(F.stock_router(), W.plan_ops(plan, router));
		const ctx = F.ctx_of(cfg, F.ROUTER_PORTS);
		const back = W.defaults_of(cfg, F.ROUTER_PORTS, { key_only: false, keys: [] });

		eq(back.ports.roles, plan.ports.roles, `${name}: roles`);
		eq(back.internet, plan.internet, `${name}: internet`);
		eq(back.wifi, plan.wifi, `${name}: wifi`);
		eq(back.system, plan.system, `${name}: system`);
		eq(errors(back, ctx), [], `${name}: valid`);
		eq(W.plan_ops(back, ctx), [], `${name}: stages nothing`);
	}
});

test('a stock router reads as a single-WAN plan', () => {
	const p = W.defaults_of(F.stock_router(), F.ROUTER_PORTS, { key_only: false, keys: [F.KEY] });

	eq(p.ports.roles, { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' });
	eq(p.internet, { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] });
	eq(p.lan, { address: '192.168.1.1', mask: 24, dhcp: { start: '192.168.1.100', end: '192.168.1.249', leasetime: 12 }, domain: 'lan', dns: { mode: 'provider' } });
	eq(p.wifi, { country: 'US', networks: [{ network: 'lan', enabled: true, ssid: 'OpenWrt', encryption: 'none', bands: ['2g', '5g'] }] });
	eq(p.admin, { ssh: { key_only: false, keys: [F.KEY] } });
	eq(p.mesh, { mode: 'router' });
});

/* ── ports (shared with orbo.ports, #25) ─────────────────────────────── */

test('board ports and roles', () => {
	eq(P.board_ports(F.ROUTER_BOARD), F.ROUTER_PORTS);
	eq(P.board_ports({ network: { lan: { device: 'eth0' }, wan: { device: 'eth1' } } }), F.QEMU_PORTS);
	eq(P.suggested_of(F.ROUTER_PORTS), { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' });
	eq(P.roles_of(F.ROUTER_PORTS, F.stock_router().network), { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' });

	// setRoles round trip: roles → ops → roles
	for (let roles in [
		{ wan: 'wan', lan1: 'wan2', lan2: 'off', lan3: 'guest', lan4: 'iot' },
		{ wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'wan', lan4: 'lan' },
	]) {
		const b = U.builder(F.stock_router());

		P.port_ops(b, F.ROUTER_PORTS, roles, {});
		eq(P.roles_of(F.ROUTER_PORTS, F.apply_ops(F.stock_router(), b.ops()).network), roles, sprintf('%J', roles));
	}

	eq(P.check_roles(F.ROUTER_PORTS, { wan: 'wan' }, 'roles.', {}).errors[0], { field: 'roles.lan1', code: 'required' });
});

/* ── builder, changes, restore ───────────────────────────────────────── */

test('builder merges sets and drops no-ops; changes_of labels them', () => {
	const b = U.builder(F.stock_router());

	b.set('network', 'wan', { device: 'wan.7' });
	b.set('network', 'wan', { device: 'wan', proto: 'pppoe' });
	b.set('network', 'lan', { proto: 'static' });
	b.ensure('orbo', 'uplink', 'wan', { name: 'Fiber', note: '' });
	b.set('orbo', 'wan', { name: 'Fibre' });
	b.add('firewall', 'rule', { name: 'x', proto: [] });

	eq(b.ops(), [
		{ op: 'set', config: 'network', section: 'wan', values: { proto: 'pppoe' } },
		{ op: 'add', config: 'orbo', type: 'uplink', name: 'wan', values: { name: 'Fibre' } },
		{ op: 'add', config: 'firewall', type: 'rule', values: { name: 'x' } },
	]);
	eq(U.changes_of(b.ops(), 'Setup wizard'), [
		{ config: 'network', op: 'set', section: 'wan', option: 'proto', value: 'pppoe', label: 'Setup wizard' },
		{ config: 'orbo', op: 'add', section: 'wan', value: 'uplink', label: 'Setup wizard' },
		{ config: 'orbo', op: 'set', section: 'wan', option: 'name', value: 'Fibre', label: 'Setup wizard' },
		{ config: 'firewall', op: 'add', section: '@rule[+0]', value: 'rule', label: 'Setup wizard' },
		{ config: 'firewall', op: 'set', section: '@rule[+0]', option: 'name', value: 'x', label: 'Setup wizard' },
	]);
});

test('restore replaces each config as a whole', () => {
	const cur = F.stock_router();
	const backup = F.conf({
		system: [['cfg0abc12', 'system', { hostname: 'restored', zonename: 'UTC' }, true], ['ntp', 'timeserver', { enabled: '0' }]],
	});
	const ops = W.restore_ops(cur, backup);

	ok(stageable(ops, cur), 'stageable');

	const after = F.apply_ops(cur, ops);
	const sys = U.sections(after, 'system', 'system');

	eq([length(sys), sys[0].hostname, sys[0].ttylogin, after.system.ntp.enabled, after.system.ntp.server], [1, 'restored', null, '0', null]);
	eq(after.network, cur.network, 'configs not in the backup untouched');

	eq(W.archive_entries('etc/\netc/config/\netc/config/network\n./etc/config/system\netc/config/luci\netc/shadow\n'), {
		configs: ['network', 'system'],
		paths: { network: 'etc/config/network', system: './etc/config/system' },
		skipped: ['etc/config/luci', 'etc/shadow'],
	});
});

test('status helpers', () => {
	ok(!W.password_set('root:::0:99999:7:::\n'), 'empty hash');
	ok(W.password_set('daemon:*:0:0:99999:7:::\nroot:$1$x$y:19000:0:99999:7:::\n'), 'hash');
	ok(!W.password_set('root:!:0:0:99999:7:::'), 'locked');
	eq([W.configured({ configured: '1' }, false), W.configured({ configured: '0' }, true), W.configured({}, true), W.configured({}, false), W.configured({ finished_at: '5' }, true)],
		[true, false, true, false, false]);
	eq(W.steps_of([]), ['welcome', 'admin', 'ports', 'internet', 'lan', 'system', 'review']);
	eq(W.status_radios({ radio1: { config: { band: '5g' } }, radio0: { config: { band: '2g' } } }, {}), [{ radio: 'radio0', band: '2g' }, { radio: 'radio1', band: '5g' }]);
	eq([W.lease_hours('12h'), W.lease_hours('2d'), W.lease_hours('600'), W.lease_hours('infinite')], [12, 48, 1, 12]);
	eq([W.step_of('mesh.ticket'), W.uci_issue('wireless.home_2g.key', 'bad-value').step], ['internet', 'wifi']);
	eq(W.op_fields([{ op: 'set', config: 'network', section: 'lan' }], { 'ops.0.section': 'not-found' }), { 'network.lan': 'not-found' });
});

done();
