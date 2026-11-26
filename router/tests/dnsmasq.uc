#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/dnsmasq.uc`, exit 0 = pass.
// Takes about 2 minutes.
//
// dnsmasq survives repeated applies (#141). Each orbo.apply that changes dhcp makes procd run
// dnsmasq's reload, which restarts the instance and then signals it; when the signal reaches the
// new jail before it is up, the jail dies and procd counts a crash. With procd's default retry
// (5) the sixth such race left the router without DNS and DHCP until reboot; Orbo sets procd's
// respawn retry to 0 (always respawn). This test:
//   1. checks the setting reached the running dnsmasq instance (service list: respawn.retry 0);
//   2. applies and keeps 10 dhcp changes in a row (lease time 11h / back), each one rewriting
//      dnsmasq's config file (so a real restart), and checks after each one that dnsmasq answers
//      on 127.0.0.1:53 again within 20 s;
//   3. checks procd never gave up on dnsmasq (no "crash loop" line in the log).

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

function session() {
	const s = conn.call('session', 'create', { timeout: 600 });
	const sid = s.ubus_rpc_session;

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['dhcp', 'read'], ['dhcp', 'write']] });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*']] });
	return sid;
}

function api(sid, method, args) {
	return conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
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

/** dnsmasq answers a name it serves itself (localhost, from /etc/hosts): no upstream needed. */
function dns_answers() {
	return match(sh('nslookup localhost 127.0.0.1 2>&1'), /Name:[ \t]*localhost/) != null;
}

function instances() {
	return conn.call('service', 'list', { name: 'dnsmasq' })?.dnsmasq?.instances ?? {};
}

const LOG = "logread | grep -E 'dnsmasq\\[[0-9]+\\]: (started|exiting)|crash loop|jail' | tail -n 40";

/* 1. procd's respawn setting ───────────────────────────────────────── */

const inst = instances();

check('a dnsmasq instance is registered', length(inst) > 0, inst);
for (let name, i in inst)
	check(`instance ${name}: respawn retry 0 (always respawn)`, i?.respawn?.retry == 0, i?.respawn);
check('dnsmasq answers before the applies', wait_until(dns_answers, 20), sh('nslookup localhost 127.0.0.1 2>&1'));

const crash_loops = () => +trim(sh("logread | grep -c 'dnsmasq.*crash loop'"));
const crash_loops_before = crash_loops();

/* 2. ten dhcp applies in a row ─────────────────────────────────────── */

let lan = null;

cursor().foreach('dhcp', 'dhcp', (s) => { if (s.interface == 'lan') lan ??= s['.name']; });
check('dhcp section of lan found', lan != null);

const before = cursor().get('dhcp', lan, 'leasetime');
const value = (i) => (i % 2) ? before : '11h';
const A = session();

for (let i = 0; lan != null && i < 10; i++) {
	const v = value(i);
	const ops = v == null
		? [{ op: 'delete', config: 'dhcp', section: lan, options: ['leasetime'] }]
		: [{ op: 'set', config: 'dhcp', section: lan, values: { leasetime: v } }];
	let s = api(A, 'stage', { ops, label: `dnsmasq test ${i + 1}` });

	if (!check(`apply ${i + 1}: staged`, s?.state == 'staged', s))
		break;

	s = api(A, 'apply', { timeout: 60 });
	check(`apply ${i + 1}: confirming`, s?.state == 'confirming', s);

	// The UI waits for the checks before offering Keep; so does the test (dns among them).
	s = wait_until(() => {
		const st = api(A, 'status');
		return (st?.state != 'confirming' || !length(filter(st?.checks ?? [], (c) => c.status == 'pending'))) ? st : null;
	}, 40);
	check(`apply ${i + 1}: no check failed`, s?.state == 'confirming' && !length(filter(s?.checks ?? [], (c) => c.status == 'fail')), s);

	s = api(A, 'keep');
	check(`apply ${i + 1}: kept`, s?.last?.outcome == 'kept', s);
	check(`apply ${i + 1}: lease time ${v ?? '(default)'}`, cursor().get('dhcp', lan, 'leasetime') == v);
	check(`apply ${i + 1}: dnsmasq answers within 20 s`, wait_until(dns_answers, 20), sh(LOG));
}

/* 3. procd never gave up ───────────────────────────────────────────── */

check('dnsmasq still running', wait_until(() => trim(sh('pidof dnsmasq')) != '', 15), sh(LOG));
check('no new "crash loop" for dnsmasq',
	crash_loops() <= crash_loops_before, sh(LOG));
check('lease time back to its value before the test', cursor().get('dhcp', lan, 'leasetime') == before);
printf('%s\n', sh(LOG));

conn.call('session', 'destroy', { ubus_rpc_session: A });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
