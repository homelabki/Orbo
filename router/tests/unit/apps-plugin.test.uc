// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// apps (#78): drives the cron collector (router/libexec/orbo-apps) and the rpcd plugin
// (router/ucode/orbo-apps.uc) against fake files, UCI and init script: nothing without netifyd,
// on/off writes the local-only conf and runs the init script, exports are counted once.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const T0 = 1795350000;
const EXPORT = '/var/run/netifyd/sink-request.json';
const USAGE = '/tmp/orbo/apps/usage.json';

global.FAKE = {
	wall: T0,
	files: {},
	dirs: {},
	listings: { '/etc/rc.d': ['S19dnsmasq', 'S50dropbear'] },
	uciconf: {},
	system: [],
};
global.time = () => global.FAKE.wall;
global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	if (index(cmd, '/etc/init.d/netifyd enable') == 0)
		push(F.listings['/etc/rc.d'], 'S50netifyd');
	else if (index(cmd, '/etc/init.d/netifyd disable') == 0)
		F.listings['/etc/rc.d'] = filter(F.listings['/etc/rc.d'], (n) => n != 'S50netifyd');
	else if (index(cmd, '/etc/init.d/netifyd restart') == 0) {
		F.files['/var/run/netifyd/netifyd.pid'] = '777\n';
		F.links ??= {};
		F.links['/proc/777/exe'] = '/usr/sbin/netifyd';
		F.listings['/proc'] = ['1', '777'];
	}
	else if (index(cmd, '/etc/init.d/netifyd stop') == 0) {
		delete F.links?.['/proc/777/exe'];
		F.listings['/proc'] = ['1'];
	}

	return index(cmd, 'pidof') == 0 ? 1 : 0;
};

global.ORBO_APPS_TEST = true;

const here = sourcepath(0, true);
const collector = loadfile(here + '/../../libexec/orbo-apps')();
const api = loadfile(here + '/../../ucode/orbo-apps.uc')()['orbo.apps'];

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

function export_flows(flows) {
	global.FAKE.files[EXPORT] = sprintf('%J', { flows: { 'br-lan': flows } });
	global.FAKE.mtimes ??= {};
	global.FAKE.mtimes[EXPORT] = global.FAKE.wall;
}

const yt = (rx, tx) => ({ detected_application_name: 'netify.youtube', local_mac: '8c:79:f5:1a:22:41', other_bytes: rx, local_bytes: tx, other_type: 'remote', ip_nat: false });

test('without netifyd: status says so, setEnabled is not-found, the collector does nothing', () => {
	eq(call('status').data, { installed: false, enabled: false, running: false, local_only: false, apps: [], days: [] });
	eq(call('setEnabled', { enabled: true }), { code: 4, data: { error: { kind: 'not-found', message: 'netifyd is not installed', fields: { package: 'not-found' } } } });
	export_flows([yt(1, 1)]);
	collector.collect();
	eq(global.FAKE.files[USAGE], null);
	eq(global.FAKE.system, []);
});

test('installed with --no-scripts: UCI says enabled, but it is off until setEnabled', () => {
	global.FAKE.files['/etc/init.d/netifyd'] = '#!/bin/sh /etc/rc.common\n';
	global.FAKE.files['/etc/netifyd.conf'] = '[netifyd]\nenable_sink = no\n';
	global.FAKE.uciconf.netifyd = { cfg01: { '.type': 'netifyd', '.name': 'cfg01', enabled: '1', autoconfig: '1' } };

	const s = call('status').data;

	eq([s.installed, s.enabled, s.running, s.local_only, s.apps, s.since], [true, false, false, false, [], null]);
	eq(length(s.days), 1);
	collector.collect();
	eq(global.FAKE.files[USAGE], null, 'collector: off');
});

test('setEnabled true: local-only conf, UCI, enable + restart', () => {
	eq(call('setEnabled', {}).data.error.fields, { enabled: 'required' });
	global.FAKE.system = [];

	const s = call('setEnabled', { enabled: true }).data;

	eq([s.enabled, s.running, s.local_only], [true, true, true]);
	ok(index(global.FAKE.files['/etc/netifyd.conf'], 'enable_updates = no') > 0);
	eq(global.FAKE.perms['/etc/netifyd.conf.orbo-tmp'], 0644);
	eq(global.FAKE.uciconf.netifyd.cfg01.enabled, '1');
	ok(index(global.FAKE.commits, 'netifyd') >= 0, 'committed');
	eq(global.FAKE.system, ['/etc/init.d/netifyd enable >/dev/null 2>&1', '/etc/init.d/netifyd restart >/dev/null 2>&1']);
});

test('the collector counts each export once', () => {
	global.FAKE.wall = T0 + 60;
	export_flows([yt(5000, 100), { ...yt(10, 0), detected_application_name: 'Unknown' }]);
	collector.collect();
	global.FAKE.wall = T0 + 120;
	collector.collect();	// same file

	let s = call('status').data;

	eq(s.apps[0], { id: 'netify.youtube', name: 'YouTube', rx: 5000, tx: 100, category: 'video', devices: [{ mac: '8C:79:F5:1A:22:41', rx: 5000, tx: 100 }] });
	eq(s.apps[1].id, 'unknown');
	eq([s.since, s.updated], [T0 + 60, T0 + 60]);

	export_flows([yt(1000, 0)]);
	collector.collect();
	s = call('status').data;
	eq([s.apps[0].rx, s.updated], [6000, T0 + 120]);
	eq(global.FAKE.perms[USAGE + '.tmp'], 0600, 'RAM state is private');

	// A held lock (another run) skips the run.
	global.FAKE.dirs['/tmp/orbo/apps/lock'] = global.FAKE.wall;
	global.FAKE.wall = T0 + 180;
	export_flows([yt(1, 0)]);
	collector.collect();
	eq(call('status').data.apps[0].rx, 6000, 'locked');
	eq(call('reset').data.error.kind, 'conflict');
	delete global.FAKE.dirs['/tmp/orbo/apps/lock'];
});

test('reset clears the counters; the export already seen is not counted again', () => {
	const s = call('reset').data;

	eq([s.apps, s.since], [[], T0 + 180]);
	collector.collect();
	eq(call('status').data.apps[0].rx, 1, 'the new export counts');
	collector.collect();
	eq(call('status').data.apps[0].rx, 1);
});

test('the next day moves today into the history', () => {
	global.FAKE.wall = T0 + 86400;

	let s = call('status').data;

	eq(s.apps, [], 'status rolls over too');
	eq(length(s.days), 2);
	eq(s.days[0].apps, [{ id: 'netify.youtube', name: 'YouTube', rx: 1, tx: 0 }]);
});

test('setEnabled false: stop and disable, data kept', () => {
	global.FAKE.system = [];

	const s = call('setEnabled', { enabled: false }).data;

	eq([s.enabled, s.running], [false, false]);
	eq(global.FAKE.uciconf.netifyd.cfg01.enabled, '0');
	eq(global.FAKE.system[0], '/etc/init.d/netifyd stop >/dev/null 2>&1');
	eq(global.FAKE.system[1], '/etc/init.d/netifyd disable >/dev/null 2>&1');
	ok(global.FAKE.files[USAGE] != null);
});

test('running (#236): from /proc when the pid file is missing or stale, never from cmdline', () => {
	const F = global.FAKE;

	F.links ??= {};
	F.files['/var/run/netifyd/netifyd.pid'] = '555\n';
	F.links['/proc/555/exe'] = '/bin/busybox';
	F.links['/proc/888/exe'] = '/usr/sbin/netifyd';
	F.listings['/proc'] = ['1', '555', '888', 'self'];
	eq(call('status').data.running, true, 'stale pid file, found by the /proc scan');

	delete F.files['/var/run/netifyd/netifyd.pid'];
	eq(call('status').data.running, true, 'no pid file yet');

	delete F.links['/proc/888/exe'];
	F.files['/proc/555/cmdline'] = '/usr/sbin/netifyd\0';
	eq(call('status').data.running, false, 'cmdline alone does not count');

	F.files['/proc/555/comm'] = 'netifyd\n';
	eq(call('status').data.running, true, 'exe link unreadable: its comm');
});

done();
