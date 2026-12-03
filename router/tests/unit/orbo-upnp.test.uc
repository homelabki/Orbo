// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives the rpcd plugin router/ucode/orbo-upnp.uc (#51) against a fake miniupnpd: status when it
// is missing, stopped and running; clear empties the lease file, flushes its chains and restarts it.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const T0 = 1795350000;
const LEASES = '/var/run/miniupnpd.leases';

function miniupnpd(F, on) {
	F.listings['/proc'] = filter(F.listings['/proc'], (p) => p != '1234');
	delete F.links['/proc/1234/exe'];

	if (on) {
		push(F.listings['/proc'], '1234');
		F.links['/proc/1234/exe'] = '/usr/sbin/miniupnpd';
	}
}

function router(installed) {
	const F = {
		wall: T0,
		files: {},
		exec: {},
		system: [],
		// Processes (#241): by executable, /proc/<pid>/exe. pid 1 is procd, 1234 miniupnpd when running.
		listings: { '/proc': ['1', 'self'] },
		links: { '/proc/1/exe': '/sbin/procd' },
		uciconf: { upnpd: {} },
	};

	if (installed) {
		F.exec['/etc/init.d/miniupnpd'] = true;
		F.uciconf.upnpd.config = { '.type': 'upnpd', '.name': 'config', enabled: '1', upnp_lease_file: LEASES };
		F.files[LEASES] = `UDP:3074:192.168.1.38:3074:${T0 + 600}:Xbox\nTCP:3075:192.168.1.38:3075:0:Xbox\n`;
		miniupnpd(F, true);
	}

	return F;
}

global.time = () => global.FAKE.wall;
global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	if (index(cmd, '/etc/init.d/miniupnpd stop') == 0)
		miniupnpd(F, false);

	if (index(cmd, '/etc/init.d/miniupnpd start') == 0)
		miniupnpd(F, true);

	return 0;
};

const here = sourcepath(0, true);
global.FAKE = router(false);
const api = loadfile(here + '/../../ucode/orbo-upnp.uc')()['orbo.upnp'];

function call(method, args) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => push(replies, { code: code ?? 0, data }),
	};
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

test('not installed', () => {
	global.FAKE = router(false);
	eq(call('status'), { code: 0, data: { installed: false, enabled: false, running: false, mappings: [] } });
	eq(call('clear'), { code: 4, data: { error: { kind: 'not-found', message: 'miniupnpd is not installed', fields: { package: 'not-found' } } } });
	eq(global.FAKE.system, [], 'nothing run');
});

test('running: the mappings from the lease file', () => {
	global.FAKE = router(true);
	eq(call('status').data, {
		installed: true, enabled: true, running: true,
		mappings: [
			{ proto: 'UDP', ext_port: 3074, ip: '192.168.1.38', port: 3074, description: 'Xbox', expires: T0 + 600 },
			{ proto: 'TCP', ext_port: 3075, ip: '192.168.1.38', port: 3075, description: 'Xbox' },
		],
	});
	global.FAKE.wall = T0 + 601;
	eq(length(call('status').data.mappings), 1, 'expired one left out');
});

test('stopped or off: no mappings in force', () => {
	global.FAKE = router(true);
	miniupnpd(global.FAKE, false);
	global.FAKE.uciconf.upnpd.config.enabled = '0';
	eq(call('status').data, { installed: true, enabled: false, running: false, mappings: [] });
});

test('clear: stop, empty the file, flush, start again', () => {
	global.FAKE = router(true);
	const r = call('clear');
	eq(r.code, 0);
	eq(r.data, { installed: true, enabled: true, running: true, mappings: [], cleared: 2 });
	eq(global.FAKE.files[LEASES], '');
	eq(global.FAKE.system, [
		'/etc/init.d/miniupnpd stop >/dev/null 2>&1',
		'nft flush chain inet fw4 upnp_forward >/dev/null 2>&1',
		'nft flush chain inet fw4 upnp_prerouting >/dev/null 2>&1',
		'nft flush chain inet fw4 upnp_postrouting >/dev/null 2>&1',
		'/etc/init.d/miniupnpd start >/dev/null 2>&1',
	]);
});

test('clear while off: not started again, no file created', () => {
	global.FAKE = router(true);
	global.FAKE.uciconf.upnpd.config.enabled = '0';
	miniupnpd(global.FAKE, false);
	delete global.FAKE.files[LEASES];
	const r = call('clear');
	eq(r.data.cleared, 0);
	eq(r.data.running, false);
	eq(global.FAKE.files[LEASES], null);
	ok(!length(filter(global.FAKE.system, (c) => index(c, 'start') >= 0)), 'not started');
});

test('running (#241): by executable from /proc, no pidof', () => {
	global.FAKE = router(true);
	global.FAKE.links['/proc/1234/exe'] = '/usr/sbin/miniupnpd (deleted)';
	eq(call('status').data.running, true, 'binary upgraded while it runs');

	global.FAKE.links['/proc/1234/exe'] = '/bin/busybox';
	global.FAKE.files['/proc/1234/cmdline'] = '/usr/sbin/miniupnpd\0-f\0';
	eq(call('status').data.running, false, 'cmdline alone does not count');
	eq(global.FAKE.system, [], 'nothing run');
});

test('a custom lease file from the config', () => {
	global.FAKE = router(true);
	global.FAKE.uciconf.upnpd.config.upnp_lease_file = '/tmp/upnp.leases';
	global.FAKE.files['/tmp/upnp.leases'] = 'TCP:80:192.168.1.5:80:0:web\n';
	eq(call('status').data.mappings, [{ proto: 'TCP', ext_port: 80, ip: '192.168.1.5', port: 80, description: 'web' }]);
});

done();
