// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.proc (#241): process liveness by /proc/<pid>/exe, with the fs stub.

'use strict';

import { test, eq, ok, done } from 't';
import { readlink, lsdir, realpath } from 'fs';
import { proc } from 'orbo.proc';

const P = proc({ readlink, lsdir, realpath });

function fake() {
	global.FAKE = {
		files: { '/proc/300/cmdline': '/usr/sbin/netifyd\0-R\0' },
		listings: { '/proc': ['1', '2', '300', '412', 'self', 'net', 'sys'] },
		links: {
			'/proc/1/exe': '/sbin/procd',
			'/proc/300/exe': '/bin/busybox',
			'/proc/412/exe': '/usr/sbin/miniupnpd',
			'/proc/self/exe': '/usr/sbin/miniupnpd',
			'/bin/sh': 'busybox',
			'/usr/sbin/tailscale': '/tmp/orbo-tailscale/tailscaled',
		},
	};
}

test('exe_of: the link, pids only, a replaced binary as its path', () => {
	fake();
	eq(P.exe_of(1), '/sbin/procd');
	eq(P.exe_of('412'), '/usr/sbin/miniupnpd');
	eq(P.exe_of(2), null, 'kernel thread');
	eq(P.exe_of(999), null, 'gone');
	eq([P.exe_of('self'), P.exe_of(''), P.exe_of(null), P.exe_of(0), P.exe_of('1/../412'), P.exe_of(-1)], [null, null, null, null, null, null]);

	global.FAKE.links['/proc/412/exe'] = '/usr/sbin/miniupnpd (deleted)';
	eq(P.exe_of(412), '/usr/sbin/miniupnpd');
});

test('pid_running: one path or several, never from cmdline', () => {
	fake();
	ok(P.pid_running('412', '/usr/sbin/miniupnpd'));
	ok(P.pid_running(412, ['/usr/sbin/tailscaled', '/usr/sbin/miniupnpd']));
	ok(!P.pid_running(300, '/usr/sbin/netifyd'), 'cmdline alone does not count');
	ok(!P.pid_running(999, '/usr/sbin/miniupnpd'));
	ok(!P.pid_running('', '/usr/sbin/miniupnpd'));
});

test('find_exe: scans /proc, skips self and non-pids', () => {
	fake();
	eq(P.find_exe('/usr/sbin/miniupnpd'), '412');
	eq(P.find_exe('/usr/sbin/netifyd'), null);

	global.FAKE.listings['/proc'] = null;
	eq(P.find_exe('/sbin/procd'), null, 'no /proc');
});

test('real: symbolic links resolved', () => {
	fake();
	eq(P.real('/bin/sh'), '/bin/busybox');
	eq(P.real('/usr/sbin/tailscale'), '/tmp/orbo-tailscale/tailscaled');
	eq(P.real('/usr/bin/ucode'), '/usr/bin/ucode');
});

done();
