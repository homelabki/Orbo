// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure wizard logic (router/lib/orbo/wizard.uc, ports.uc, uciops.uc): validation → WizardIssues on
// the right steps, plan → UCI ops on several plans (single WAN, dual WAN, the QEMU image),
// round trips (defaults of the staged config stage nothing) and restore.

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
		'lan.dhcp.start': 'lan:overlap', 'lan.guest.address': 'lan:overlap',
	});
});

test('router packages (#403): without https-dns-proxy, encrypted DNS comes after setup', () => {
	const p = F.router_plan(), ctx = F.ctx_of(F.stock_router(), F.ROUTER_PORTS, { doh: false });

	p.lan.dns = { mode: 'encrypted' };
	eq(codes(W.validate_plan(p, ctx).warnings)['lan.dns.mode'], 'lan:later');

	const ops = W.plan_ops(p, ctx);
	const dns = filter(ops, (o) => (o.config == 'orbo' && (o.name ?? o.section) == 'dns') || o.config == 'https-dns-proxy');

	eq(map(dns, (o) => o.values), [{ doh_pending: 'setup' }]);
	ok(!length(filter(ops, (o) => o.config == 'dhcp' && o.values?.server != null)), 'the provider\'s DNS until then');
	ok(!('lan.dns.mode' in keys(codes(W.validate_plan(p, router).warnings))), 'installed: nothing to say');

	const cfg = F.stock_router();

	cfg.orbo.dns = { '.type': 'dns', '.name': 'dns', doh_pending: 'setup' };
	eq(W.defaults_of(cfg, F.ROUTER_PORTS, null).lan.dns, { mode: 'encrypted' }, 'reads back as chosen');
});

test('router packages (#403): what each role installs', () => {
	const p = F.router_plan();

	p.lan.dns = { mode: 'provider' };
	eq(W.router_features(p), ['mwan3', 'sqm', 'wireguard', 'doh']);
	p.router_packages = false;
	eq(W.router_features(p), []);
	p.lan.dns = { mode: 'encrypted' };
	eq(W.router_features(p), ['doh'], 'an answer that needs one keeps it');
	eq(W.router_features({ ...F.dual_plan(), router_packages: false, lan: p.lan }), ['mwan3', 'doh']);
	p.router_packages = 'no';
	eq(codes(errors(p, router)).router_packages != null, true);

	for (let inet in [{ mode: 'ap' }, { mode: 'satellite', satellite: {} }, { mode: 'switch' }, { mode: 'wwan', wwan: { bridge: true } }])
		eq(W.router_features({ ...p, router_packages: true, internet: inet }), [], inet.mode);
});

test('router packages (#403): one uplink writes nothing for a missing mwan3', () => {
	const cfg = F.stock_router();

	cfg.mwan3 = null;
	eq(length(filter(W.plan_ops(F.router_plan(), F.ctx_of(cfg, F.ROUTER_PORTS)), (o) => o.config == 'mwan3')), 0);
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

test('malformed plans never throw', () => {
	for (let p in [{}, { admin: 3, ports: [], internet: 'x', lan: null, wifi: { networks: [1, null] }, system: [] },
		{ admin: { ssh: { keys: 'x' } }, ports: { roles: 'x' }, internet: { mode: 'dual', uplinks: [7], dual: { members: 'x' } }, lan: { dhcp: 1, dns: 2 }, wifi: { networks: [{ bands: 'x', band_ssids: 3 }] }, system: {} }])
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
	eq([m.failover.use_member, m.failover.last_resort, m.default_rule_v4.use_policy], [['wan_m1_w3', 'wan2_m2_w1'], 'default', 'failover']);
	eq([after.orbo.wan2.name, after.wireless.guest_5g.ssid], ['Cable', 'Orbo-Guest']);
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
	eq([W.step_of('internet.uplinks.0.proto'), W.uci_issue('wireless.home_2g.key', 'bad-value').step], ['internet', 'wifi']);
	eq(W.op_fields([{ op: 'set', config: 'network', section: 'lan' }], { 'ops.0.section': 'not-found' }), { 'network.lan': 'not-found' });
});

// A radio that joins an upstream Wi-Fi can serve access points too only if its driver allows both at once.
const IW_OK = 'Wiphy phy0\n\tSupported interface modes:\n\t\t * managed\n\t\t * AP\n\tvalid interface combinations:\n' +
	'\t\t * #{ managed } <= 16, #{ AP, mesh point } <= 16,\n\t\t   total <= 16, #channels <= 1, STA/AP BI must match\n\tHT Capability overrides:\n\t\t * MCS: ff\n';
const IW_ONE = 'Wiphy phy1\n\tvalid interface combinations:\n\t\t * #{ managed, AP } <= 1,\n\t\t   total <= 1, #channels <= 1\n';

test('wifi: client + access point on one radio', () => {
	eq([
		W.ap_sta_of_combos([{ limits: [{ types: { managed: true }, max: 1 }, { types: { ap: true, mesh_point: true }, max: 8 }], maxnum: 8 }]),
		W.ap_sta_of_combos([{ limits: [{ types: { managed: true, ap: true }, max: 2 }], maxnum: 2 }]),
		W.ap_sta_of_combos([{ limits: [{ types: { managed: true, ap: true }, max: 1 }], maxnum: 1 }]),
		W.ap_sta_of_combos([{ limits: [{ types: { ap: true }, max: 8 }], maxnum: 8 }]),
		W.ap_sta_of_combos(null),
	], [true, true, false, false, false]);
	eq([W.ap_sta_of_iw(IW_OK), W.ap_sta_of_iw(IW_ONE), W.ap_sta_of_iw('Wiphy phy2\n'), W.ap_sta_of_iw(''), W.ap_sta_of_iw(null)],
		[true, false, false, null, null]);
	eq(W.status_radios({ radio0: { config: { band: '2g' } }, radio1: { config: { band: '5g' } } }, {}, { radio0: false }),
		[{ radio: 'radio0', band: '2g', ap_sta: false }, { radio: 'radio1', band: '5g' }]);

	const p = F.router_plan();

	p.internet = { mode: 'wwan', uplinks: [], wwan: { radio: 'radio0', ssid: 'Cafe', hidden: false, encryption: 'psk2', key: 'cafe-wifi-2026', backup: false } };
	p.ports.roles.wan = 'lan';
	eq(W.wwan_blocked(router.cfg, p.internet, { radio0: false }), { radio: 'radio0', band: '2g' });
	eq(W.wwan_blocked(router.cfg, p.internet, { radio0: true }), null);
	eq(codes(errors(p, { ...router, ap_sta: { radio0: false } })), {
		'wifi.networks.0.bands.0': 'wifi:wwan-radio',
		'wifi.networks.1.bands.0': 'wifi:wwan-radio',
	}, 'no access point on the upstream radio');
	eq(codes(errors(p, { ...router, ap_sta: { radio0: true } })), {}, 'the driver allows both');

	p.wifi.networks = [{ ...p.wifi.networks[0], enabled: false }];
	eq(codes(errors(p, { ...router, ap_sta: { radio0: false } })), {}, 'no Wi-Fi served: nothing to block');
});

// dns (#56): encrypted DNS also creates the https-dns-proxy instances the servers point at.
test('lan: encrypted DNS stages the DoH instances when https-dns-proxy has none', () => {
	const cfg = F.stock_router();

	cfg['https-dns-proxy'] = {
		config: { '.type': 'main', '.name': 'config', '.index': 0 },
	};

	const p = F.router_plan();

	p.lan.dns = { mode: 'encrypted' };

	const ops = W.plan_ops(p, F.ctx_of(cfg, F.ROUTER_PORTS));
	const hdp = filter(ops, (o) => o.config == 'https-dns-proxy');

	eq(map(hdp, (o) => [o.op, o.name ?? o.section, o.values?.listen_port]), [
		['set', 'config', null], ['add', 'orbo_doh1', '5053'], ['add', 'orbo_doh2', '5054'],
	]);
	eq(filter(W.plan_ops(F.router_plan(), router), (o) => o.config == 'https-dns-proxy'), [], 'not for other modes');
});

/* ── bridge mode (#232) ──────────────────────────────────────────────── */

function bridge_plan() {
	const p = F.router_plan();

	p.ports.roles = { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };
	p.internet = { mode: 'wwan', uplinks: [], wwan: { radio: 'radio1', ssid: 'Box-1234', hidden: false, encryption: 'psk2', key: 'box-wifi-2026', backup: false, bridge: true } };
	return p;
}

test('bridge: needs relayd and the Wi-Fi-only mode; warns that the address changes', () => {
	const p = bridge_plan();
	const ctx = { ...router, relayd: true, wwan: { address: '192.168.1.37', mask: 24 } };

	eq(codes(errors(p, { ...router, relayd: false })), { 'internet.wwan.bridge': 'internet:not-found' });

	const r = W.validate_plan(p, ctx);

	eq(codes(r.errors), {});
	ok(codes(r.warnings)['internet.wwan.bridge'] == 'internet:reconnect', 'reconnect warning');
	ok(codes(r.warnings)['lan.address'] == null, 'no LAN reconnect on top');

	const rc = W.reconnect_of(p, r.warnings, ctx);

	eq([rc.bridge, rc.url, rc.fallback, rc.hostname], ['on', 'http://192.168.1.37:8888', 'http://192.168.254.1:8888', 'OpenWrt']);
	eq(W.reconnect_of(p, r.warnings, { ...ctx, wwan: null }).url, 'http://192.168.254.1:8888', 'not joined yet: the fallback');

	const d = F.dual_plan();

	d.wwan = { ...p.internet.wwan, backup: true };
	d.internet.wwan = { ...p.internet.wwan, backup: true };
	ok(codes(errors(d, ctx))['internet.wwan.bridge'] == 'internet:bad-value', 'not with wired uplinks');
});

test('bridge: plan ops, round trip, and back to router mode', () => {
	const ctx = { ...router, relayd: true, wwan: null };
	const p = bridge_plan();
	const ops = W.plan_ops(p, ctx);

	ok(stageable(ops, ctx.cfg), 'stageable');

	const cfg = F.apply_ops(F.stock_router(), ops);

	eq([cfg.network.relay.proto, cfg.network.relay.network, cfg.network.lan.ipaddr], ['relay', ['lan', 'wwan'], '192.168.254.1/24']);
	eq([cfg.dhcp.lan.ignore, cfg.orbo.bridge.lan_ipaddr], ['1', '192.168.1.1/24']);
	eq([cfg.firewall.orbo_wwan.masq, cfg.firewall.orbo_wwan.input, cfg.firewall.orbo_wwan_lan.src], [null, 'ACCEPT', 'wwan']);

	const bctx = { ...ctx, cfg };
	const back = W.defaults_of(cfg, F.ROUTER_PORTS, { key_only: false, keys: [] });

	eq(back.internet.wwan.bridge, true, 'read back as bridged');
	eq([back.lan.address, back.lan.mask], ['192.168.1.1', 24], 'the router-mode LAN address');
	eq(errors(back, bctx), []);
	eq(W.validate_plan(back, bctx).warnings, [], 'no reconnect');
	eq(W.plan_ops(back, bctx), [], 'stages nothing');

	// Back to a repeater: relay gone, LAN address and DHCP back.
	delete back.internet.wwan.bridge;

	const r = W.validate_plan(back, bctx);

	eq(W.reconnect_of(back, r.warnings, bctx).bridge, 'off');

	const routed = F.apply_ops(cfg, W.plan_ops(back, bctx));

	eq([routed.network.relay, routed.orbo.bridge, routed.network.lan.ipaddr, routed.dhcp.lan.ignore], [null, null, '192.168.1.1/24', null]);
	eq([routed.firewall.orbo_wwan.masq, routed.firewall.orbo_wwan_lan], ['1', null]);
});

/* ── mesh (#250): satellite mode ─────────────────────────────────────── */

import * as M from 'orbo.mesh';

const SAT_CODE = M.encode_code({ v: 1, id: 'orbo-1a2b3c4d', k: 'secret-mesh-key-0123', b: '5g', c: 44, w: 80, s: 'Main-Home', e: 'sae-mixed', p: 'main-password-1', l: '192.168.1.1/24', h: 'Orbo-Main' });
const MESH_WPAD = { wpad: { ft: true, rrm: true, wnm: true, mesh: true }, radios: [] };

function satellite_plan(backhaul) {
	const p = F.router_plan();

	p.internet = { mode: 'satellite', uplinks: [], satellite: { code: SAT_CODE, backhaul: backhaul ?? 'wireless' } };
	return p;
}

test('satellite: checks the code and the mesh wpad; warns that the address changes', () => {
	const ctx = { ...router, mesh: MESH_WPAD };

	eq(codes(errors(satellite_plan(), { ...router, mesh: { wpad: { mesh: false } } })), { 'internet.satellite.backhaul': 'internet:not-found' });
	eq(codes(errors(satellite_plan('wired'), { ...router, mesh: { wpad: { mesh: false } } })), {}, 'wired: any wpad');

	const bad = satellite_plan();

	bad.internet.satellite.code = 'ORBO1-nope';
	eq(codes(errors(bad, ctx)), { 'internet.satellite.code': 'internet:bad-value' });

	const r = W.validate_plan(satellite_plan(), ctx);

	eq(codes(r.errors), {});
	ok(codes(r.warnings)['internet.satellite'] == 'internet:reconnect', 'reconnect warning');

	const rc = W.reconnect_of(satellite_plan(), r.warnings, ctx);

	eq([rc.bridge, rc.satellite, rc.url, rc.fallback, rc.main], ['on', true, 'http://192.168.254.1:8888', 'http://192.168.254.1:8888', 'Orbo-Main']);
	eq(rc.ssid, null, 'no Wi-Fi step on a satellite');
});

test('satellite: plan ops (every port LAN, DHCP client, backhaul), round trip, back to router mode', () => {
	const ctx = { ...router, mesh: MESH_WPAD };
	const ops = W.plan_ops(satellite_plan(), ctx);

	ok(stageable(ops, ctx.cfg), 'stageable');

	const cfg = F.apply_ops(F.stock_router(), ops);

	eq([cfg.network.satellite.proto, cfg.network.lan.ipaddr, cfg.network.wan.disabled], ['dhcp', '192.168.254.1/24', '1']);
	eq([cfg.dhcp.lan.ignore, cfg.orbo.mesh.role, cfg.orbo.mesh.lan_ipaddr], ['1', 'satellite', '192.168.1.1/24']);
	eq([cfg.wireless.orbo_mesh.mode, cfg.wireless.orbo_mesh.mesh_id], ['mesh', 'orbo-1a2b3c4d']);

	const sctx = { ...ctx, cfg };
	const back = W.defaults_of(cfg, F.ROUTER_PORTS, { key_only: false, keys: [] });

	eq([back.internet.mode, back.internet.satellite.backhaul], ['satellite', 'wireless'], 'read back as a satellite');
	eq([back.lan.address, back.lan.mask], ['192.168.1.1', 24], 'the router-mode LAN address');
	eq(errors(back, sctx), []);
	eq(W.validate_plan(back, sctx).warnings, [], 'no reconnect');
	eq(W.plan_ops(back, sctx), [], 'stages nothing');

	// Back to router mode with a wired uplink.
	const routed_plan = F.router_plan();
	const r = W.validate_plan(routed_plan, sctx);

	eq(W.reconnect_of(routed_plan, r.warnings, sctx).bridge, 'off');

	const routed = F.apply_ops(cfg, W.plan_ops(routed_plan, sctx));

	eq([routed.network.satellite, routed.orbo.mesh, routed.network.lan.ipaddr, routed.dhcp.lan.ignore, routed.wireless.orbo_mesh], [null, null, '192.168.1.1/24', null, null]);
});

/* ── access point mode (#345) ────────────────────────────────────────── */

function ap_plan() {
	const p = F.router_plan();

	p.internet = { mode: 'ap', uplinks: [] };
	return p;
}

test('access point: no uplink, no code; warns that the address changes', () => {
	const ctx = { ...router, mesh: { wpad: { mesh: false } } };
	const r = W.validate_plan(ap_plan(), ctx);

	eq(codes(r.errors), {});
	ok(codes(r.warnings)['internet.ap'] == 'internet:reconnect', 'reconnect warning');
	eq(codes(r.warnings)['internet.satellite'], null);

	const rc = W.reconnect_of(ap_plan(), r.warnings, ctx);

	eq([rc.bridge, rc.satellite, rc.ap, rc.url, rc.fallback, rc.main], ['on', true, true, 'http://192.168.254.1:8888', 'http://192.168.254.1:8888', null]);

	const main = { ...ctx, cfg: json(sprintf('%J', ctx.cfg)) };

	main.cfg.orbo.mesh = { '.type': 'mesh', '.name': 'mesh', role: 'main' };
	eq(codes(errors(ap_plan(), main)), { 'internet.ap.role': 'internet:not-allowed' });
});

test('access point: plan ops (every port LAN, DHCP client, own Wi-Fi with roaming), round trip, back', () => {
	const ctx = { ...router, mesh: { wpad: { ft: true, rrm: true, wnm: false, mesh: false } } };
	const plan = ap_plan();
	const ops = W.plan_ops(plan, ctx);

	ok(stageable(ops, ctx.cfg), 'stageable');

	const cfg = F.apply_ops(F.stock_router(), ops);
	const home = filter(plan.wifi.networks, (n) => n.network == 'lan')[0];

	eq([cfg.network.satellite.proto, cfg.network.lan.ipaddr, cfg.network.wan.disabled], ['dhcp', '192.168.254.1/24', '1']);
	eq([cfg.dhcp.lan.ignore, cfg.orbo.mesh.role, cfg.orbo.mesh.lan_ipaddr, cfg.orbo.mesh.code], ['1', 'ap', '192.168.1.1/24', null]);
	eq(cfg.wireless.orbo_mesh, null);

	for (let band in home.bands) {
		eq([cfg.wireless[`home_${band}`].ssid, cfg.wireless[`home_${band}`].ieee80211r], [home.ssid, '1'], `own Home Wi-Fi with roaming on ${band}`);
		eq(cfg.wireless[`home_${band}`].bss_transition, null);
	}

	for (let n, s in cfg.wireless)
		if (s['.type'] == 'wifi-iface' && s.network in ['guest', 'iot'])
			eq(s.disabled, '1', `${n} off`);

	const sctx = { ...ctx, cfg };
	const back = W.defaults_of(cfg, F.ROUTER_PORTS, { key_only: false, keys: [] });

	eq([back.internet.mode, back.internet.uplinks, back.internet.satellite], ['ap', [], null], 'read back as an access point');
	eq([back.lan.address, back.lan.mask], ['192.168.1.1', 24], 'the router-mode LAN address');
	eq(errors(back, sctx), []);
	eq(W.validate_plan(back, sctx).warnings, [], 'no reconnect');
	eq(W.plan_ops(back, sctx), [], 'stages nothing');

	// Back to router mode with a wired uplink.
	const routed_plan = F.router_plan();
	const r = W.validate_plan(routed_plan, sctx);
	const rc = W.reconnect_of(routed_plan, r.warnings, sctx);

	eq([rc.bridge, rc.ap], ['off', null]);

	const routed = F.apply_ops(cfg, W.plan_ops(routed_plan, sctx));

	eq([routed.network.satellite, routed.orbo.mesh, routed.network.lan.ipaddr, routed.dhcp.lan.ignore], [null, null, '192.168.1.1/24', null]);
});

/* ── Guest and Smart home on an access point (#353) ──────────────────── */

test('access point with side networks: tagged on every port, no address, round trip, back to router', () => {
	const ctx = { ...router, mesh: { wpad: { ft: true, rrm: true, wnm: false, mesh: false } } };
	const plan = ap_plan();

	plan.internet.ap = { side: 'yes' };
	eq(codes(errors(plan, ctx)), { 'internet.ap.side': 'internet:bad-value' });
	plan.internet.ap = { side: true };
	eq(codes(errors(plan, ctx)), {});

	const side = map(filter(plan.wifi.networks, (n) => n.network != 'lan'), (n) => n.network);

	ok(length(side) > 0, 'the plan has side networks');

	const ops = W.plan_ops(plan, ctx);

	ok(stageable(ops, ctx.cfg), 'stageable');

	const cfg = F.apply_ops(F.stock_router(), ops);
	const vlan = (c, vid) => filter(values(c.network), (s) => s['.type'] == 'bridge-vlan' && s.vlan == vid)[0];
	const ports = map(vlan(cfg, '1').ports, (e) => split(e, ':')[0]);

	eq(sort([...ports]), sort(map(F.ROUTER_PORTS, (p) => p.device)), 'every port untagged on the LAN');
	eq([cfg.network.lan.device, cfg.network.satellite.device], ['br-lan.1', 'br-lan.1'], 'DHCP on the LAN VLAN');

	for (let n in side) {
		const vid = n == 'guest' ? '40' : '30';

		eq(vlan(cfg, vid).ports, map(ports, (d) => `${d}:t`), `${n} tagged on every port`);
		eq([cfg.network[n].device, cfg.network[n].proto, cfg.network[n].ipaddr], [`br-lan.${vid}`, 'none', null], `${n} has no address`);

		for (let w in plan.wifi.networks)
			if (w.network == n)
				for (let band in w.bands)
					eq(cfg.wireless[`${n}_${band}`].disabled, w.enabled === false ? '1' : null, `${n} Wi-Fi as in the plan`);

		const zone = filter(values(cfg.firewall), (s) => s['.type'] == 'zone' && s.name == n)[0];

		eq(zone?.input, 'REJECT', `${n} cannot reach the access point`);
	}

	const sctx = { ...ctx, cfg };
	const back = W.defaults_of(cfg, F.ROUTER_PORTS, { key_only: false, keys: [] });

	eq(back.internet.ap, { side: true }, 'read back');

	for (let n in side)
		ok(back.lan[n]?.address != null, `${n} keeps its router-mode address`);

	eq(errors(back, sctx), []);
	eq(W.plan_ops(back, sctx), [], 'stages nothing');

	// The side networks off again, still an access point.
	const off_plan = json(sprintf('%J', back));

	delete off_plan.internet.ap;

	const off = F.apply_ops(cfg, W.plan_ops(off_plan, sctx));

	eq(off.orbo.mesh.side, null);

	for (let n in side) {
		eq(length(filter(vlan(off, n == 'guest' ? '40' : '30').ports ?? [], (e) => match(e, /:t$/))), 0, `${n} no longer tagged`);

		for (let name, w in off.wireless)
			if (w['.type'] == 'wifi-iface' && w.network == n)
				eq(w.disabled, '1', `${name} off`);
	}

	// Back to router mode.
	const routed_plan = F.router_plan();
	const rops = W.plan_ops(routed_plan, sctx);

	ok(stageable(rops, cfg), 'router mode stageable');

	const routed = F.apply_ops(cfg, rops);

	for (let n in side) {
		eq(routed.network[n].proto, 'static', `${n} routed again`);
		eq(routed.network[n].ipaddr != null, true, `${n} has an address`);
		eq(length(filter(vlan(routed, n == 'guest' ? '40' : '30').ports ?? [], (e) => match(e, /:t$/))), 0, `${n} untagged in router mode`);
	}

	const members = filter(values(routed.network), (s) => s['.type'] == 'device' && s.name == 'br-lan')[0].ports;

	ok(!(routed.network.wan.device in members), 'the WAN port left the bridge');
	eq([routed.orbo.mesh, routed.network.satellite], [null, null]);
});

test('wired satellite with the code\'s Guest network (#353): created here, round trip, back to router', () => {
	const ctx = { ...router, mesh: MESH_WPAD };
	const plan = satellite_plan();
	const code = M.encode_code({ ...M.decode_code(plan.internet.satellite.code), n: { guest: { s: 'Main-Guest', e: 'psk2', p: 'main-guest-pass', b: ['2g'] } } });

	plan.internet.satellite = { code, backhaul: 'wired' };
	eq(errors(plan, ctx), []);

	const ops = W.plan_ops(plan, ctx);

	ok(stageable(ops, ctx.cfg), 'stageable');

	const cfg = F.apply_ops(F.stock_router(), ops);

	eq([cfg.network.guest.device, cfg.network.guest.proto, cfg.network.guest.ipaddr, cfg.network.satellite.device], ['br-lan.40', 'none', null, 'br-lan.1']);
	eq([cfg.wireless.guest_2g.ssid, cfg.wireless.guest_2g.key, cfg.wireless.guest_2g.disabled], ['Main-Guest', 'main-guest-pass', null]);
	eq(filter(values(cfg.firewall), (s) => s['.type'] == 'zone' && s.name == 'guest')[0]?.input, 'REJECT', 'guests cannot reach the satellite');

	const sctx = { ...ctx, cfg };
	const back = W.defaults_of(cfg, F.ROUTER_PORTS, { key_only: false, keys: [] });

	eq(errors(back, sctx), []);
	eq(W.plan_ops(back, sctx), [], 'stages nothing');

	const rops = W.plan_ops(F.router_plan(), sctx);

	ok(stageable(rops, cfg), 'router mode stageable');

	const routed = F.apply_ops(cfg, rops);

	eq([routed.network.guest.proto, routed.orbo.mesh], ['static', null]);
});

done();
