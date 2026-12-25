#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/localnames.uc`, exit 0 = pass.
//
// Local names (#361). The DNS screen stages plain UCI ops (ui/src/routes/dns/names.ts); this test stages
// the same ones through orbo.apply and checks what dnsmasq answers:
//   1. a `domain` section with a short name answers <name>.<local domain>, IPv4 and IPv6;
//   2. a `cname` section answers with the address of its target;
//   3. an anonymous section made in LuCI keeps answering and is left as it was;
//   4. removed names stop answering.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return out ?? '';
}

function wait_until(fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return null;
}

const sid = conn.call('session', 'create', { timeout: 600 }).ubus_rpc_session;

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['dhcp', 'read'], ['dhcp', 'write']] });
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*']] });

function api(method, args) {
	return conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
}

/** Stage, apply, wait for the checks, keep. */
function change(what, ops) {
	let s = api('stage', { ops, label: what });

	if (!check(`${what}: staged`, s?.state == 'staged', s))
		return;

	s = api('apply', { timeout: 60 });
	check(`${what}: confirming`, s?.state == 'confirming', s);
	s = wait_until(() => {
		const st = api('status');
		return (st?.state != 'confirming' || !length(filter(st?.checks ?? [], (c) => c.status == 'pending'))) ? st : null;
	}, 40);
	s = api('keep');
	check(`${what}: kept`, s?.last?.outcome == 'kept', s);
}

const lookup = (name, type) => sh(`nslookup -type=${type} ${name} 127.0.0.1 2>&1`);

/** The answer holds the address (the server's own line is 127.0.0.1). */
const answers = (name, type, ip) => wait_until(() => index(lookup(name, type), ip) >= 0, 20) != null;

/* setup: a section as LuCI writes it */

const uci = cursor();
let main = null;

uci.foreach('dhcp', 'dnsmasq', (s) => { main ??= s; });

const domain = main?.domain ?? 'lan';

check('dnsmasq expands names (OpenWrt default)', main?.expandhosts == '1', main);

const luci = uci.add('dhcp', 'domain');

uci.set('dhcp', luci, 'name', 'orbotest-luci');
uci.set('dhcp', luci, 'ip', '192.168.1.203');
uci.set('dhcp', luci, 'comments', 'made in LuCI');
uci.commit('dhcp');

/* 1-3. add */

check('the name does not answer before', index(lookup(`orbotest-nas.${domain}`, 'a'), '192.168.1.201') < 0);

change('add names', [
	{ op: 'add', config: 'dhcp', type: 'domain', name: 'orbo_name_orbotest_nas', values: { name: 'orbotest-nas', ip: '192.168.1.201' } },
	{ op: 'add', config: 'dhcp', type: 'domain', name: 'orbo_name_orbotest_nas_2', values: { name: 'orbotest-nas', ip: 'fd00:361::201' } },
	{ op: 'add', config: 'dhcp', type: 'cname', name: 'orbo_name_orbotest_files', values: { cname: `orbotest-files.${domain}`, target: `orbotest-nas.${domain}` } },
]);

check('IPv4 answer', answers(`orbotest-nas.${domain}`, 'a', '192.168.1.201'), lookup(`orbotest-nas.${domain}`, 'a'));
check('IPv6 answer', answers(`orbotest-nas.${domain}`, 'aaaa', 'fd00:361::201'), lookup(`orbotest-nas.${domain}`, 'aaaa'));
check('other name answers with the address of its target',
	answers(`orbotest-files.${domain}`, 'a', '192.168.1.201'), lookup(`orbotest-files.${domain}`, 'a'));
check('the name made in LuCI answers',
	answers(`orbotest-luci.${domain}`, 'a', '192.168.1.203'), lookup(`orbotest-luci.${domain}`, 'a'));

let kept = null;

cursor().foreach('dhcp', 'domain', (s) => { if (s.name == 'orbotest-luci') kept = s; });
check('the section made in LuCI is unchanged',
	kept?.['.anonymous'] && kept?.ip == '192.168.1.203' && kept?.comments == 'made in LuCI', kept);

/* 4. edit, then remove (the LuCI one too, by its section id) */

change('edit a name', [
	{ op: 'set', config: 'dhcp', section: 'orbo_name_orbotest_nas', values: { ip: '192.168.1.202' } },
]);
check('new address', answers(`orbotest-nas.${domain}`, 'a', '192.168.1.202'), lookup(`orbotest-nas.${domain}`, 'a'));

change('remove names', [
	{ op: 'delete', config: 'dhcp', section: 'orbo_name_orbotest_files' },
	{ op: 'delete', config: 'dhcp', section: 'orbo_name_orbotest_nas' },
	{ op: 'delete', config: 'dhcp', section: 'orbo_name_orbotest_nas_2' },
	...(kept ? [{ op: 'delete', config: 'dhcp', section: kept['.name'] }] : []),
]);
check('dnsmasq answers after the removal',
	wait_until(() => match(sh('nslookup localhost 127.0.0.1 2>&1'), /Name:[ \t]*localhost/), 20) != null);
for (let n in ['orbotest-nas', 'orbotest-files', 'orbotest-luci'])
	check(`${n} no longer answers`,
		wait_until(() => index(lookup(`${n}.${domain}`, 'a'), '192.168.1.20') < 0, 20) != null, lookup(`${n}.${domain}`, 'a'));

let left = 0;

cursor().foreach('dhcp', null, (s) => { if (index(sprintf('%J', s), 'orbotest') >= 0) left++; });
check('nothing left in the config', left == 0);

conn.call('session', 'destroy', { ubus_rpc_session: sid });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
