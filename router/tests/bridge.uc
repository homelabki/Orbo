#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/bridge.uc`, exit 0 = pass.
//
// Bridge mode (#232): `orbo.wan setBridge` against the real rpcd, staging through orbo.apply. The VM has
// no radio, so the Wi-Fi uplink is only staged (an empty wireless config is enough), the ports become LAN
// as in repeater mode, then setBridge stages the relayd pseudo-bridge on top. Nothing is applied: moving
// the LAN to the fallback subnet would cut the network the test runs over. relayd is installed with apk
// (what the install card does) when the feed answers, and removed again; without it, only the refusal
// is checked.

import * as ubus from 'ubus';
import { readfile, popen, writefile, unlink, access } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function note(msg) {
	printf('note %s\n', msg);
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function session() {
	const sid = conn.call('session', 'create', { timeout: 300 }).ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.ports', '*'], ['orbo.wan', '*']] });
	return sid;
}

const apply = (sid, method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });

/** Through uhttpd's /ubus on 8888, so error bodies arrive: [status, body]. */
function http_call(sid, object, method, args) {
	writefile('/tmp/orbo-bridge-req.json', sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args] }));
	const p = popen("uclient-fetch -q -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-bridge-req.json http://127.0.0.1:8888/ubus 2>/dev/null", 'r');
	const out = p.read('all');
	p.close();
	unlink('/tmp/orbo-bridge-req.json');
	try { return json(out)?.result; } catch (e) { return out; }
}

const A = session();
const made_wireless = readfile('/etc/config/wireless') == null;

if (made_wireless)
	writefile('/etc/config/wireless', '');

/* refusals before anything is staged ────────────────────────────────── */

let h = http_call(A, 'orbo.wan', 'setBridge', { enabled: true });

check('no Wi-Fi uplink, a WAN port: refused, nothing staged',
	h?.[0] == 2 && h?.[1]?.error?.fields?.wwan == 'not-found' && h?.[1]?.error?.fields?.wan == 'not-allowed', h);
check('nothing staged', apply(A, 'status')?.state == 'idle');

h = http_call(A, 'orbo.wan', 'setBridge', { enabled: false });
check('off on a router that is not bridged: nothing to stage', h?.[0] == 0 && h?.[1]?.status?.state == 'idle', h);

/* a repeater, staged ────────────────────────────────────────────────── */

const wwan = apply(A, 'stage', { label: 'Repeater mode: internet from Upstairs', ops: [
	{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'wwan', values: { device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Upstairs', encryption: 'psk2', key: 'upstairs-pass' } },
	{ op: 'add', config: 'network', type: 'interface', name: 'wwan', values: { proto: 'dhcp', metric: '30' } },
	{ op: 'add', config: 'firewall', type: 'zone', name: 'orbo_wwan', values: { name: 'wwan', network: ['wwan'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' } },
	{ op: 'add', config: 'firewall', type: 'forwarding', name: 'orbo_lan_wwan', values: { src: 'lan', dest: 'wwan' } },
] });

check('Wi-Fi uplink staged', wwan?.state == 'staged', wwan);
check('ports staged as LAN', conn.call('orbo.ports', 'setRoles', { roles: { eth1: 'lan', eth0: 'lan' }, ubus_rpc_session: A })?.state == 'staged');

/* relayd ────────────────────────────────────────────────────────────── */

const had_relayd = access('/usr/sbin/relayd');

if (!had_relayd)
	note(sh('apk add relayd 2>&1 | tail -n 3'));

if (!access('/usr/sbin/relayd')) {
	note('relayd could not be installed (feed unreachable?): only the refusal is checked');
	h = http_call(A, 'orbo.wan', 'setBridge', { enabled: true });
	check('without relayd: refused with relayd not-found', h?.[0] == 2 && h?.[1]?.error?.fields?.relayd == 'not-found', h);
}
else {
	h = http_call(A, 'orbo.wan', 'setBridge', { enabled: true });

	const r = h?.[1];

	check('bridge on: staged', h?.[0] == 0 && r?.status?.state == 'staged', h);
	check('bridge on: hostname, port and fallback in the reply', type(r?.hostname) == 'string' && r?.port == 8888 && r?.fallback == '192.168.254.1', r);

	const net = conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A })?.values ?? {};
	const dhcp = conn.call('uci', 'get', { config: 'dhcp', ubus_rpc_session: A })?.values ?? {};
	const fw = conn.call('uci', 'get', { config: 'firewall', ubus_rpc_session: A })?.values ?? {};
	const orbo = conn.call('uci', 'get', { config: 'orbo', ubus_rpc_session: A })?.values ?? {};

	check('relay interface over lan and wwan', net.relay?.proto == 'relay' && sprintf('%J', net.relay?.network) == '["lan","wwan"]' &&
		net.relay?.forward_dhcp == '1', net.relay);
	check('LAN on the fallback address', net.lan?.ipaddr == '192.168.254.1/24', net.lan);
	check('no DHCP or RA on the LAN', dhcp.lan?.ignore == '1' && dhcp.lan?.ra == 'disabled' && dhcp.lan?.dhcpv6 == 'disabled', dhcp.lan);
	check('wwan zone open, no masquerade', length(filter(values(fw), (z) => z['.type'] == 'zone' && z.name == 'wwan' && z.input == 'ACCEPT' && z.masq == null)) == 1 &&
		fw.orbo_wwan_lan?.src == 'wwan', fw);
	check('router-mode settings saved', orbo.bridge?.lan_ipaddr != null, orbo.bridge);
	check('labelled Bridge mode', 'Bridge mode' in uniq(map(apply(A, 'diff')?.changes ?? [], (c) => c.label)));

	apply(A, 'discard');
	check('discarded', apply(A, 'status')?.state == 'idle');

	if (!had_relayd)
		note(sh('apk del relayd 2>&1 | tail -n 2'));
}

apply(A, 'discard');

if (made_wireless)
	unlink('/etc/config/wireless');

conn.call('session', 'destroy', { ubus_rpc_session: A });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
