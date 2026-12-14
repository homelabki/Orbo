#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/check.uc`, exit 0 = pass.
//
// Guided connection check (#357) with the real commands: a run through `orbo.check start` (QEMU's user network
// may not answer pings, so only the link, the address and that it ends are certain), and the tools.

import * as ubus from 'ubus';

const conn = ubus.connect(null, 30);
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
}

const call = (method, args) => conn.call('orbo.check', method, args ?? {});

function wait_for(done) {
	let s = null;

	for (let i = 0; i < 90; i++) {
		s = call('status');

		if (done(s))
			break;

		sleep(1000);
	}

	return s;
}

let s = call('start');

check('start answers at once, running', s?.running === true, s ?? conn.error());
s = wait_for((x) => x?.running === false);
printf('     %J\n', s);
check('the check ended with a verdict', type(s?.verdict) == 'string' && s?.finished != null, s);
check('it checked wan: link and address', s?.line?.interface == 'wan' && s?.steps?.[0]?.status == 'ok' && s?.steps?.[1]?.status == 'ok', s);
check('every step has a result', length(s?.steps) == 6, s?.steps);

for (let t in [['ping', '127.0.0.1', /0% packet loss/], ['dns', 'localhost', /Name:[ \t]*localhost/], ['trace', '127.0.0.1', /traceroute to 127\.0\.0\.1/]]) {
	const r = call('tool', { kind: t[0], host: t[1] });

	check(`${t[0]} starts`, r?.tool?.kind == t[0], r ?? conn.error());
	s = wait_for((x) => x?.tool?.running === false);
	check(`${t[0]} output`, match(s?.tool?.output ?? '', t[2]) != null, s?.tool);
}

check('a bad host is refused', call('tool', { kind: 'ping', host: '-f' }) == null || call('tool', { kind: 'ping', host: '-f' })?.error != null);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
