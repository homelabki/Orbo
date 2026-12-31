#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/switch.uc`, exit 0 = pass.
//
// Switch mode (#401) on the real rpcd and netifd, with the layout OpenWrt gives Realtek switches: one
// VLAN-aware bridge named `switch`, Home on `switch.1`, no WAN in board.json. eth0 (the port of this test's
// SSH session) and five veth ports stand in for the switch's. The roles are applied and kept through safe apply,
// then a second change is reverted; what counts is the VLAN table netifd reports. Everything is put back at the end.
// run.sh installs ip-full and kmod-veth first.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { access, popen, readfile, writefile } from 'fs';

const conn = ubus.connect();
const IP = '/usr/libexec/ip-full';
const PORTS = ['eth0', 'sw2', 'sw3', 'sw4', 'sw5', 'sw6'];
const FILES = ['/etc/config/network', '/etc/config/orbo', '/etc/config/firewall', '/etc/config/dhcp', '/etc/board.json'];
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r'), out = p.read('all'), rc = p.close();
	return { rc, out: trim(out ?? '') };
}

function wait_for(pred) {
	for (let i = 0; i < 40; i++) {
		if (pred())
			return true;

		system('sleep 1');
	}

	return false;
}

const iface = (name) => conn.call(`network.interface.${name}`, 'status', {});
const same = (a, b) => sprintf('%J', a) == sprintf('%J', b);

/** netifd's VLAN table of the bridge: { vid: { port: 'u' or 't' } }. */
function table() {
	const out = {};

	for (let v in conn.call('network.device', 'status', { name: 'switch' })?.['bridge-vlans'] ?? []) {
		out[`${v.id}`] = {};

		for (let p in v.ports ?? [])
			// "eth0:t", "eth0:*", "eth0"
			out[`${v.id}`][split(trim(p), ':')[0]] = index(p, ':t') > 0 ? 't' : 'u';
	}

	return out;
}

if (!check('ip-full is there', access(IP)))
	exit(1);

const saved = {};

for (let f in FILES)
	saved[f] = readfile(f);

const sid = conn.call('session', 'create', { timeout: 600 }).ubus_rpc_session;
const objects = [];

for (let n in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
	push(objects, [n, 'read'], [n, 'write']);

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.ports', '*'], ['orbo.wizard', '*'], ['orbo.mesh', '*']] });

const call = (object, method, args) => conn.call(object, method, { ...(args ?? {}), ubus_rpc_session: sid });
const roles = (over) => {
	const out = {};

	for (let p in PORTS)
		out[p] = over?.[p] ?? 'lan';

	return out;
};

try {
	const lan = cursor().get_all('network', 'lan');

	/* ── the Realtek layout ─────────────────────────────────────────── */

	for (let p in slice(PORTS, 1))
		sh(`${IP} link add ${p} type veth peer name ${p}p && ${IP} link set ${p}p up`);

	writefile('/etc/board.json', sprintf('%J', { model: { id: 'orbo,switch', name: 'Orbo test switch' }, network: { lan: { ports: PORTS, protocol: 'static' } } }));

	const c = cursor();

	c.foreach('network', 'device', (s) => {
		if (s.name == 'br-lan')
			c.delete('network', s['.name']);
	});
	c.set('network', 'switch', 'device');
	c.set('network', 'switch', 'name', 'switch');
	c.set('network', 'switch', 'type', 'bridge');
	c.set('network', 'lan_vlan', 'bridge-vlan');
	c.set('network', 'lan_vlan', 'device', 'switch');
	c.set('network', 'lan_vlan', 'vlan', '1');
	c.set('network', 'lan_vlan', 'ports', join(' ', PORTS));
	c.set('network', 'lan', 'device', 'switch.1');
	c.commit('network');
	system('/etc/init.d/network reload >/dev/null 2>&1');

	check('netifd: Home up on switch.1', wait_for(() => iface('lan')?.up && iface('lan')?.l3_device == 'switch.1'), iface('lan'));
	check('netifd: every port untagged in VLAN 1', wait_for(() => length(table()['1']) == length(PORTS)), conn.call('network.device', 'status', { name: 'switch' }));

	/* ── the wizard proposes a switch; its plan validates ───────────── */

	let r = call('orbo.wizard', 'status');

	check('wizard: switch mode proposed, no Internet step', r?.switch === true && !('internet' in r.steps), r);

	const plan = call('orbo.wizard', 'defaults')?.plan;

	plan.admin.password = 'orbo-switch-ci-password';
	plan.internet = { mode: 'switch', uplinks: [] };
	plan.ports.roles = roles({ eth0: 'trunk', sw2: 'guest' });
	r = call('orbo.wizard', 'validate', { plan });

	const has = (config, section, option, value) =>
		length(filter(r?.changes ?? [], (x) => x.config == config && x.section == section && x.option == option && x.value == value)) > 0;

	check('wizard: the switch plan validates', r?.valid == true, r?.errors);
	check('wizard: role switch, address by DHCP on switch.1', has('orbo', 'mesh', 'role', 'switch') && has('network', 'satellite', 'device', 'switch.1'), r?.changes);
	check('wizard: the reconnect guide', r?.reconnect?.switch == true && index(r?.reconnect?.fallback ?? '', '192.168.254.1') > 0, r?.reconnect);

	/* ── a network per port, applied ────────────────────────────────── */

	// Only the role: with the wizard's plan the LAN address would move away from this test's SSH session.
	const o = cursor();

	o.set('orbo', 'mesh', 'mesh');
	o.set('orbo', 'mesh', 'role', 'switch');
	o.commit('orbo');

	r = call('orbo.ports', 'list');
	check('list: every port, Home', same(map(r?.ports ?? [], (p) => [p.device, p.role, p.suggested]), map(PORTS, (p) => [p, 'lan', 'lan'])), r);
	check('list: byte counters', type(r?.ports?.[0]?.rx_bytes) == 'int' && r.ports[0].rx_bytes > 0, r?.ports?.[0]);

	r = call('orbo.ports', 'setRoles', { roles: roles({ eth0: 'wan' }) });
	check('no WAN on a switch', r?.error?.fields?.['roles.eth0'] == 'bad-value' || r == null, r);

	const want = roles({ eth0: 'trunk', sw2: 'guest', sw3: 'iot', sw4: 'off' });

	r = call('orbo.ports', 'setRoles', { roles: want });
	check('roles staged', r?.state == 'staged', r ?? conn.error());
	check('the staged roles read back', same(call('orbo.ports', 'getRoles')?.roles, want), call('orbo.ports', 'getRoles'));

	call('orbo.apply', 'apply', { timeout: 60 });

	const T = { '1': { eth0: 'u', sw5: 'u', sw6: 'u' }, '40': { eth0: 't', sw2: 'u' }, '30': { eth0: 't', sw3: 'u' } };
	const is = (t) => {
		const now = table();

		for (let vid, ports in t)
			if (!same(map(sort(keys(ports)), (p) => [p, ports[p]]), map(sort(keys(now[vid] ?? {})), (p) => [p, now[vid][p]])))
				return false;

		return true;
	};

	check('applied: the VLAN table of the bridge', wait_for(() => is(T)), conn.call('network.device', 'status', { name: 'switch' })?.['bridge-vlans']);
	check('applied: Home did not move', iface('lan')?.up && iface('lan')?.l3_device == 'switch.1' && iface('lan')?.['ipv4-address']?.[0] != null, iface('lan'));
	check('applied: no second bridge', !access('/sys/class/net/br-lan'));
	check('applied: no address on the side networks', iface('guest') == null && iface('iot') == null);
	r = call('orbo.apply', 'keep');
	check('kept', r?.state == 'idle', r);

	/* ── a change that is not kept ──────────────────────────────────── */

	r = call('orbo.ports', 'setRoles', { roles: { ...want, sw5: 'guest', sw2: 'lan' } });
	check('second change staged', r?.state == 'staged', r);
	call('orbo.apply', 'apply', { timeout: 60 });
	check('second change applied', wait_for(() => table()['40']?.sw5 == 'u' && table()['1']?.sw2 == 'u'), table());
	call('orbo.apply', 'revert');
	check('reverted: the VLAN table is back', wait_for(() => is(T)), table());
	call('orbo.apply', 'discard');
}
catch (e) {
	check('no exception', false, `${e}`);
	call('orbo.apply', 'revert');
	call('orbo.apply', 'discard');
}

/* ── back to the stock router ────────────────────────────────────────── */

conn.call('session', 'destroy', { ubus_rpc_session: sid });

for (let f in FILES)
	if (saved[f] != null)
		writefile(f, saved[f]);

for (let p in slice(PORTS, 1))
	sh(`${IP} link del ${p}`);

system('/etc/init.d/network reload >/dev/null 2>&1');
check('the stock LAN is back', wait_for(() => iface('lan')?.up && iface('lan')?.l3_device == 'br-lan' && length(iface('lan')?.['ipv4-address'] ?? []) > 0), iface('lan'));
system('/etc/init.d/firewall reload >/dev/null 2>&1; /etc/init.d/dnsmasq reload >/dev/null 2>&1');

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
