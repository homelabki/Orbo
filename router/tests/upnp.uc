#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/upnp.uc`, exit 0 = pass.
// Takes about 1 minute (one package download from the official feed).
//
// UPnP and DMZ (#51) against the real rpcd, procd, fw4 and miniupnpd:
//   1. orbo.upnp without miniupnpd: installed false, clear is not-found
//   2. `apk add miniupnpd-nftables` (what the install card does), then UPnP on through orbo.apply
//      (`upnpd.<section>.enabled '1'`) → keep: miniupnpd runs; mappings come from its lease file;
//      clear empties it and miniupnpd runs again; off through orbo.apply stops it
//   3. DMZ: the `orbo_dmz` redirect (wan, proto all, DNAT to one address) → keep: fw4 has the DNAT;
//      off (`enabled '0'`) removes it; deleted at the end
// It removes miniupnpd again at the end.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, writefile, access } from 'fs';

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
	const p = popen(cmd + ' 2>&1', 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

function session() {
	const s = conn.call('session', 'create', { timeout: 300 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'network', 'orbo', 'upnpd'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.upnp', '*']] });
	return sid;
}

const sid = session();
const apply = (method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
const upnp = (method) => conn.call('orbo.upnp', method, { ubus_rpc_session: sid });

function apply_keep(what, ops) {
	let s = apply('stage', { ops, label: what });
	if (!check(`${what}: staged`, s?.state == 'staged', s))
		return false;
	s = apply('apply', { timeout: 60 });
	check(`${what}: confirming`, s?.state == 'confirming', s);
	s = apply('keep');
	return check(`${what}: kept`, s?.state == 'idle' && s?.last?.outcome == 'kept', s);
}

/* 1. not installed ───────────────────────────────────────────────────── */

const had = access('/etc/init.d/miniupnpd');

if (had)
	note('miniupnpd was already installed');
else {
	let s = upnp('status');
	check('status without miniupnpd', s?.installed === false && length(s?.mappings) == 0, s);
	check('clear without miniupnpd is refused', upnp('clear') == null);
}

/* 2. UPnP ────────────────────────────────────────────────────────────── */

if (!had)
	note(sh('apk add miniupnpd-nftables | tail -n 3'));

if (check('miniupnpd installed', access('/etc/init.d/miniupnpd'))) {
	let section = null;

	cursor().foreach('upnpd', 'upnpd', (s) => { section ??= s['.name']; });
	check('upnpd config has a section', section != null);

	let s = upnp('status');
	check('status: installed, off by default', s?.installed === true && s?.enabled === false, s);

	apply_keep('UPnP on', [{ op: 'set', config: 'upnpd', section, values: { enabled: '1' } }]);
	check('enabled committed', cursor().get('upnpd', section, 'enabled') == '1');

	const ran = wait_until('miniupnpd running', () => upnp('status')?.running, 20);

	if (ran) {
		const file = cursor().get('upnpd', section, 'upnp_lease_file') ?? '/var/run/miniupnpd.leases';

		writefile(file, `UDP:3074:192.168.1.38:3074:${time() + 3600}:Xbox\nTCP:3075:192.168.1.38:3075:0:Xbox\n`);
		s = upnp('status');
		check('status: mappings from the lease file', length(s?.mappings) == 2 && s.mappings[0].ext_port == 3074 && s.mappings[0].proto == 'UDP', s);

		s = upnp('clear');
		check('clear: counted', s?.cleared == 2, s);
		check('clear: no mappings left', length(s?.mappings) == 0, s);
		wait_until('miniupnpd running again', () => upnp('status')?.running, 10);
	}
	else {
		note(sh('logread | grep -i miniupnpd | tail -n 10'));
	}

	apply_keep('UPnP off', [{ op: 'set', config: 'upnpd', section, values: { enabled: '0' } }]);
	wait_until('miniupnpd stopped', () => upnp('status')?.running === false, 20);
}

/* 3. DMZ ─────────────────────────────────────────────────────────────── */

const has_dnat = (ip) => index(sh('nft list ruleset'), `to ${ip}`) >= 0;

apply_keep('DMZ on', [{
	op: 'add', config: 'firewall', type: 'redirect', name: 'orbo_dmz',
	values: { name: 'DMZ', src: 'wan', proto: 'all', dest: 'lan', dest_ip: '192.168.1.38', target: 'DNAT' },
}]);
wait_until('fw4 DNAT to the DMZ device', () => has_dnat('192.168.1.38'), 20);

apply_keep('DMZ off', [{ op: 'set', config: 'firewall', section: 'orbo_dmz', values: { enabled: '0' } }]);
wait_until('DMZ DNAT gone', () => !has_dnat('192.168.1.38'), 20);
apply_keep('DMZ removed', [{ op: 'delete', config: 'firewall', section: 'orbo_dmz' }]);
check('orbo_dmz deleted', cursor().get('firewall', 'orbo_dmz') == null);

/* cleanup ─────────────────────────────────────────────────────────────── */

if (!had) {
	note(sh('apk del miniupnpd-nftables | tail -n 2'));
	sh('rm -f /etc/config/upnpd /etc/config/upnpd.apk-new');
	check('status after removal', upnp('status')?.installed === false);
}

conn.call('session', 'destroy', { ubus_rpc_session: sid });
printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
