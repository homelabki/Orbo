#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/exposure.uc`, exit 0 = pass.
//
// orbo.exposure (#396) against the real rpcd, nft and fw4: the firewall is seen on, off after
// `service firewall stop`, on again; a file in /etc/nftables.d with a rule is listed, one with comments
// only is not. Everything is put back at the end.

import * as ubus from 'ubus';
import { access, unlink, writefile } from 'fs';

const conn = ubus.connect();
const FILE = '/etc/nftables.d/99-orbotest.nft';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
}

const status = () => conn.call('orbo.exposure', 'status', {});

function wait_firewall(want) {
	let s;

	for (let i = 0; i < 15; i++) {
		s = status();

		if (s?.firewall == want)
			break;

		sleep(1000);
	}

	check(`firewall ${want}`, s?.firewall == want, s);
}

wait_firewall('on');

let s = status();
check('stock files hold no rule of the user', !length(filter(s?.custom, (p) => index(p, '/etc/nftables.d/') == 0)), s);

writefile(FILE, '# only a comment\n');
check('a file of comments is not listed', !(FILE in status()?.custom));
writefile(FILE, 'chain orbotest { }\n');
check('a file with a rule is listed', FILE in status()?.custom, status());
unlink(FILE);

if (access('/etc/init.d/firewall')) {
	system('/etc/init.d/firewall stop >/dev/null 2>&1');
	wait_firewall('off');
	system('/etc/init.d/firewall start >/dev/null 2>&1');
	wait_firewall('on');
}

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
