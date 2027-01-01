// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.packages (#68): the pure logic (router/lib/orbo/packages.uc) and the rpcd plugin
// (router/ucode/orbo-packages.uc) against a fake apk: the installed database, world files, feed
// lists, `apk list` and `apk add --simulate -v` output, df; which packages may be removed; jobs
// started detached, one at a time; installs refused when the flash is too small.

'use strict';

import { test, eq, ok, done } from 't';
import * as P from 'orbo.packages';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const T0 = 1795350000;
const JOBS = '/tmp/orbo/packages/jobs';

const INSTALLED = `P:base-files
V:1680-r29456
T:Base files and scripts of OpenWrt
I:63488
D:libc netifd

P:libc
V:1.2.5-r4
T:C library
I:600000

P:netifd
V:2025.10.01-r1
T:Network interface daemon
I:200000
D:libc

P:orbo
V:0.5.0-r1
T:Orbo web interface
I:742000
D:uhttpd mwan3 sqm-scripts wireguard-tools

P:uhttpd
V:2025.07.06-r1
I:80000

P:mwan3
V:2.11.18-r1
T:Dual WAN failover and load balancing
I:64512

P:sqm-scripts
V:1.6.0-r3
I:34816

P:wireguard-tools
V:1.0.20250521-r1
I:47104

P:luci
V:25.282.41922
T:LuCI web interface (collection)
I:12288

P:htop
V:3.4.1-r1
T:Interactive process viewer
I:180000
p:cmd:htop
`;

const SIM_NLB = `(1/1) Installing nlbwmon (2025.07.14-r1)
After this operation, 184 KiB of additional disk space will be used.
OK: 22 MiB in 143 packages
`;

global.FAKE = {
	wall: T0,
	dirs: {},
	lsdirs: true,
	files: {
		'/lib/apk/db/installed': INSTALLED,
		'/etc/apk/world': 'base-files\nluci\norbo\nhtop\nmwan3>=2\n',
		'/rom/etc/apk/world': 'base-files\nluci\n',
		'/etc/apk/repositories.d/distfeeds.list':
			'https://downloads.openwrt.org/releases/25.12.0/targets/armsr/armv8/packages/packages.adb\n' +
			'https://downloads.openwrt.org/releases/25.12.0/packages/aarch64_generic/base/packages.adb\n' +
			'# https://example.org/off/packages.adb\n',
		'/etc/apk/repositories.d/customfeeds.list': 'https://homelabki.github.io/Orbo/feed/packages.adb\n',
	},
	listings: { '/etc/apk/repositories.d': ['distfeeds.list', 'customfeeds.list'] },
	free_kb: 10000,
	sim: { 'nlbwmon': SIM_NLB },
	feed: { nlbwmon: 184 * 1024 },
	queries: [],
	system: [],
};
global.FAKE.popen = (cmd) => {
	const F = global.FAKE;

	if (index(cmd, 'df -k /overlay') == 0)
		return { out: `Filesystem 1K-blocks Used Available Use% Mounted on\noverlayfs:/overlay 32768 ${32768 - F.free_kb} ${F.free_kb} 69% /overlay\n`, rc: 0 };

	if (index(cmd, '/usr/bin/apk list --upgradable') == 0)
		return { out: 'mwan3-2.11.19-r1 noarch {feeds/base/mwan3} (GPL-2.0) [upgradable from: mwan3-2.11.18-r1]\nhtop-3.4.1-r1 aarch64_generic {htop} (GPL-2.0) [upgradable from: htop-3.4.0-r1]\n', rc: 0 };

	if (index(cmd, '/usr/bin/apk list -v --available') == 0)
		return { out: "nlbwmon-2025.07.14-r1 aarch64_generic {nlbwmon} (ISC)\n  Lightweight NetLink bandwidth monitor\nhtop-3.4.1-r1 aarch64_generic {htop} (GPL-2.0) [installed]\n  Interactive process viewer\n", rc: 0 };

	// #221: lists gone after a reboot: `coldpkg` is found only after apk update.
	if (index(cmd, '/usr/bin/apk update') == 0) {
		F.updated = true;
		return { out: 'OK: 9876 distinct packages available\n', rc: 0 };
	}

	if (index(cmd, "--simulate -v 'coldpkg'") > 0)
		return F.updated
			? { out: '(1/1) Installing coldpkg (1.0-r1)\nAfter this operation, 10 KiB of additional disk space will be used.\n', rc: 0 }
			: { out: 'ERROR: unable to select packages:\n  coldpkg (no such package):\n    required by: world[coldpkg]\n', rc: 1 };

	// install space (#210): the fallback size of packages apk printed no size line for.
	if (index(cmd, '/usr/bin/apk info -s ') == 0)
		return { out: "htop-3.4.1-r1 installed size:\n180 KiB\n\n", rc: 0 };

	// #403: the sizes of all missing features, from the same table as the simulated installs.
	let q = match(cmd, /^\/usr\/bin\/apk query --available (--recursive )?--format json --fields [a-z,-]+ (.*) 2>/);

	if (q) {
		push(F.queries, cmd);

		const out = [];

		for (let name in split(replace(q[2], /'/g, ''), ' '))
			if (F.feed[name])
				push(out, { name, 'installed-size': F.feed[name], ...(q[1] ? { depends: ['libc'] } : {}) });

		return { out: sprintf('%J', out), rc: 0 };
	}

	let m = match(cmd, /^\/usr\/bin\/apk (add|upgrade) --simulate -v ?(.*) 2>/);

	if (m) {
		const name = replace(m[2], /'/g, '');

		if (m[1] == 'upgrade')
			return { out: '(1/1) Upgrading mwan3 (2.11.18-r1 -> 2.11.19-r1)\nAfter this operation, 2 KiB of additional disk space will be used.\n', rc: 0 };

		if (F.sim[name])
			return { out: F.sim[name], rc: 0 };

		return { out: `ERROR: unable to select packages:\n  ${name} (no such package):\n    required by: world[${name}]\n`, rc: 1 };
	}

	return null;
};
global.time = () => global.FAKE.wall;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-packages.uc')()['orbo.packages'];

function call(method, args) {
	const replies = [];
	const req = { args: { ...(args ?? {}) }, reply: (data, code) => push(replies, { code: code ?? 0, data }) };
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

/* ── parsers ─────────────────────────────────────────────────────────── */

test('installed database, world, names', () => {
	const d = P.parse_installed(INSTALLED);

	eq(length(keys(d)), 10);
	eq(d.orbo.depends, ['uhttpd', 'mwan3', 'sqm-scripts', 'wireguard-tools']);
	eq([d.htop.installed_size, d.htop.provides], [180000, ['cmd:htop']]);
	eq(P.parse_world('a\nb>=2 c=1.0\n d@testing\n'), ['a', 'b', 'c', 'd']);
	// #270: a pin to a copied .apk (or an exact version) is dropped for the named packages only.
	eq(P.unpin_world('luci\norbo><Q1Oo7TcEi/bv+Ddgm/ambywEOjAhE=\nnetifyd=1.0\n', ['orbo']), 'luci\norbo\nnetifyd=1.0\n');
	eq(P.unpin_world('orbo=1.0.1-r1\norbo-tailscale><Q1x=\n', ['orbo', 'orbo-tailscale']), 'orbo\norbo-tailscale\n');
	eq(P.unpin_world('orbo\nluci\n', ['orbo']), null);
	eq(P.unpin_world('orbo>=1.1\norbo-x><Q1=\n', ['orbo']), null);
	eq(P.split_namever('wpad-basic-mbedtls-2025.08.26-r2'), ['wpad-basic-mbedtls', '2025.08.26-r2']);
	eq(P.split_namever('luci-25.282.41922'), ['luci', '25.282.41922']);
	eq(P.names_issues(['ok-1', 'bad name']), { 'packages.1': 'bad-name' });
	eq(P.names_issues([]), { packages: 'required' });
	eq(P.names_issues([], true), {});
});

test('apk list, simulate, df, feeds', () => {
	eq(P.parse_list('htop-3.4.1-r1 aarch64_generic {htop} (GPL-2.0) [installed]\n  Interactive process viewer\nnano-8.0-r1 aarch64_generic {nano} (GPL-3.0)\n'),
		[{ name: 'htop', version: '3.4.1-r1', installed: true, description: 'Interactive process viewer' }, { name: 'nano', version: '8.0-r1', installed: false }]);
	// #278: the line apk 3.0.5 printed on an RBR350 (`--manifest` printed nothing there).
	eq(P.parse_upgradable('orbo-1.2.0-r1 noarch {feeds/base/orbo} (Apache-2.0) [upgradable from: orbo-1.1.1-r1]\n'), { orbo: '1.2.0-r1' });
	eq(P.parse_upgradable('htop-3.4.1-r1 aarch64_generic {htop} (GPL-2.0) [installed]\nlibubox20260213-2026.02.13~abc-r1 aarch64_cortex-a53 {libubox} (ISC) [upgradable from: libubox20260213-2026.02.01~def-r1]\n'),
		{ libubox20260213: '2026.02.13~abc-r1' }, 'installed lines skipped, versions with ~');
	eq(P.parse_upgradable(''), {});
	eq(P.parse_simulate(SIM_NLB), { delta: 184 * 1024, install: ['nlbwmon'], upgrade: [], remove: [] });
	eq(P.parse_simulate('(1/1) Purging htop (3.4.1-r1)\nAfter this operation, 176 KiB of disk space will be freed.\n').remove, ['htop']);
	eq(P.parse_simulate('OK\n').delta, null);
	ok(P.no_space(1000, 1050), 'needs 10% more than it adds');
	ok(!P.no_space(1000, 1200));
	ok(!P.no_space(null, 10), 'unknown size is not refused');
	eq(P.parse_df('Filesystem 1K-blocks Used Available Use% Mounted on\n/dev/root\n 32768 22000 10768 67% /\n'), { total: 32768 * 1024, used: 22000 * 1024, free: 10768 * 1024 });
	eq(map(P.parse_feeds([global.FAKE.files['/etc/apk/repositories.d/distfeeds.list'], 'https://homelabki.github.io/Orbo/feed/packages.adb']), (f) => [f.name, f.orbo]),
		[['core', false], ['base', false], ['orbo', true]]);
});

test('removal rules', () => {
	const d = P.parse_installed(INSTALLED), w = P.parse_world(global.FAKE.files['/etc/apk/world']);

	eq(P.removal_block('orbo', d, w), 'in-use');
	eq(P.removal_block('base-files', d, w), 'required', 'essential');
	eq(P.removal_block('mwan3', d, w), 'required', 'orbo depends on it');
	eq(P.removal_block('htop', d, w), null);
	eq(P.removal_block('luci', d, w), null);
	eq(P.removal_block('uhttpd', d, w), 'required');
	eq(P.removal_block('sqm-scripts', { ...d, orbo: { ...d.orbo, depends: [] } }, w), 'dependency', 'pulled in, not asked for');
});

test('job views', () => {
	const meta = { id: 'j1', action: 'add', packages: ['htop'], started: T0 };

	eq(P.job_view(meta, null, true, 'fetch x\n(1/1) Installing htop\n', '1/4\n2/4\n'),
		{ id: 'j1', action: 'add', packages: ['htop'], started: T0, state: 'running', progress: 0.5, log: ['fetch x', '(1/1) Installing htop'] });
	eq(P.job_view(meta, 0, false, 'OK: 1 MiB\n', '').state, 'done');
	eq(P.job_view(meta, 1, false, 'ERROR: unable to select packages\n', '').error, 'ERROR: unable to select packages');
	eq(P.job_view(meta, null, false, '', '').error, 'interrupted');
});

/* ── plugin ──────────────────────────────────────────────────────────── */

test('status: counts, flash, feeds including Orbo', () => {
	const s = call('status').data;

	eq([s.installed, s.user, s.upgradable, s.orbo_feed], [10, 3, 1, true]);
	eq(s.flash, { total: 32768 * 1024, used: (32768 - 10000) * 1024, free: 10000 * 1024 });
	eq(map(s.feeds, (f) => f.name), ['orbo', 'core', 'base'], 'customfeeds.list sorts first');
	eq(s.job, null);
});

test('features: installed ones with sizes, missing ones sized from the feeds', () => {
	const f = call('features').data.features;

	eq(map(f, (x) => [x.id, x.installed, x.installed_size]),
		[['mwan3', true, 64512], ['sqm', true, 34816], ['wireguard', true, 47104], /* router packages (#403) */ ['doh', false, null], /* TV box port and Free (#425) */ ['igmpproxy', false, null], ['map', false, null], ['dslite', false, null], ['nlbwmon', false, 184 * 1024], ['ddns', false, null],
			['openvpn', false, null], ['upnp', false, null], /* casting (#362) */ ['reflector', false, null], ['netifyd', false, null],
			/* storage (#77) */ ['storage', false, null], ['smb', false, null], ['dlna', false, null],
			/* install space (#251) */ ['extroot', false, null], ['ubi', false, null],
			/* terminal (#202) */ ['terminal', false, null],
			/* notifications (#253) */ ['email', false, null],
			/* bridge (#232) */ ['relayd', false, null],
			/* mesh (#250) */ ['mesh', false, null],
			/* mesh networks (#367) */ ['vxlan', false, null],
			/* backups (#255) */ ['backup-crypt', false, null], ['backup-smb', false, null], ['backup-sftp', false, null],
			/* tailscale (#209) */ ['tailscale', false, null],
			/* home assistant (#258) */ ['mqtt', false, null], ['mqtt_tls', false, null],
			/* banip (#364) */ ['banip', false, null]]);
	eq(length(global.FAKE.queries), 2, 'two apk runs for all of them (#403)');
});

test('ethtool-full does for ethtool (#425)', () => {
	const f = (db) => filter(P.features(db, {}, {}), (x) => x.id == 'igmpproxy')[0];

	eq(P.missing_features(['igmpproxy'], { igmpproxy: {} }), ['igmpproxy']);
	eq(P.missing_features(['igmpproxy'], { igmpproxy: {}, 'ethtool-full': {} }), []);
	eq([f({ igmpproxy: { installed_size: 10 }, 'ethtool-full': { installed_size: 5 } }).installed_size, f({ igmpproxy: {} }).installed], [15, false]);
});

test('feature_costs: dependencies once, installed ones and the replaced build aside (#403)', () => {
	const db = { libc: { installed_size: 9 }, 'wpad-basic': { installed_size: 700 } };
	const direct = [{ name: 'a', 'installed-size': 10 }, { name: 'b', 'installed-size': 5 }, { name: 'wpad-mesh', 'installed-size': 1000 }];
	const tree = [{ name: 'a', 'installed-size': 10, depends: ['lib-any', 'libc', 'c>=2'] }, { name: 'b', 'installed-size': 5, depends: ['c'] },
		{ name: 'c', 'installed-size': 100, depends: ['a'], provides: [] }, { name: 'lib1', 'installed-size': 1, provides: ['lib-any', 'lib=1.0'] }, { name: 'libc', 'installed-size': 9 }];
	const wanted = [{ id: 'x', packages: ['a'] }, { id: 'y', packages: ['b', 'a'] }, { id: 'mesh', packages: ['wpad-mesh'], replaces: ['wpad-basic'] }, { id: 'z', packages: ['a', 'gone'] }];

	eq(P.feature_costs(wanted, db, direct, tree), { sizes: { x: 111, y: 116, mesh: 300 }, unavailable: { z: true } });
	eq(P.feature_costs([wanted[0]], db, direct, []).sizes, { x: 10 }, 'dependencies unknown: the package alone');
	eq([P.parse_query('ERROR'), P.parse_query(null), P.parse_query('[]')], [[], [], []]);
});

test('want: router features to install once there is Internet (#403)', () => {
	eq(call('wanted').data, { features: [], state: 'none' });
	eq(call('want', { features: ['nope'] }).data.error.fields, { 'features.0': 'unknown' });

	const r = call('want', { features: ['mwan3', 'doh'] }).data;

	eq([r.features, r.state], [['doh'], 'waiting'], 'mwan3 is there already');
	eq(json(global.FAKE.files['/etc/orbo/packages.json']).features, ['doh']);
	ok(index(global.FAKE.files['/etc/crontabs/root'], '* * * * * /usr/libexec/orbo-packages tick') >= 0);
	ok(length(filter(global.FAKE.system, (c) => index(c, '/usr/libexec/orbo-packages tick now') == 0)) == 1, 'starts at once');

	eq(call('want', { features: [] }).data.state, 'none');
	eq(global.FAKE.files['/etc/orbo/packages.json'], null);
	eq(global.FAKE.files['/etc/crontabs/root'], '');
	global.FAKE.system = [];
});

test('want: router features to install once there is Internet (#403)', () => {
	eq(call('wanted').data, { features: [], state: 'none' });
	eq(call('want', { features: ['nope'] }).data.error.fields, { 'features.0': 'unknown' });

	const r = call('want', { features: ['mwan3', 'doh'] }).data;

	eq([r.features, r.state], [['doh'], 'waiting'], 'mwan3 is there already');
	eq(json(global.FAKE.files['/etc/orbo/packages.json']).features, ['doh']);
	ok(index(global.FAKE.files['/etc/crontabs/root'], '* * * * * /usr/libexec/orbo-packages tick') >= 0);
	ok(length(filter(global.FAKE.system, (c) => index(c, '/usr/libexec/orbo-packages tick now') == 0)) == 1, 'starts at once');

	eq(call('want', { features: [] }).data.state, 'none');
	eq(global.FAKE.files['/etc/orbo/packages.json'], null);
	eq(global.FAKE.files['/etc/crontabs/root'], '');
	global.FAKE.system = [];
});

test('list: installed, upgradable, search', () => {
	const all = call('list', {}).data;

	eq(all.total, 10);
	eq(map(all.packages, (p) => p.name)[0], 'base-files');

	const mw = filter(all.packages, (p) => p.name == 'mwan3')[0];

	eq([mw.new_version, mw.blocked, mw.user], ['2.11.19-r1', 'required', true]);

	const htop = filter(all.packages, (p) => p.name == 'htop')[0];

	eq([htop.blocked, htop.user, htop.description], [null, true, 'Interactive process viewer']);
	eq(map(call('list', { filter: 'upgradable' }).data.packages, (p) => p.name), ['mwan3']);
	eq(call('list', { query: 'lucI' }).data.total, 1);
	eq(call('list', { filter: 'available', query: 'n' }).data.error.fields, { query: 'required' });

	const av = call('list', { filter: 'available', query: 'nlb' }).data.packages;

	eq(av[0], { name: 'nlbwmon', version: '2025.07.14-r1', installed: false, description: 'Lightweight NetLink bandwidth monitor' });
	eq(av[1].installed, true);
	eq(call('list', { filter: 'other' }).data.error.fields, { filter: 'bad-value' });
	eq(call('list', { limit: 1000 }).data.error.fields, { limit: 'out-of-range' });
});

test('install: one detached job, refused while one runs, refused without space', () => {
	global.FAKE.free_kb = 150;

	const tight = call('install', { feature: 'nlbwmon' });

	eq([tight.code, tight.data.error.fields], [2, { feature: 'no-space' }]);
	eq(length(global.FAKE.system), 0, 'nothing started');

	global.FAKE.free_kb = 10000;

	const j = call('install', { feature: 'nlbwmon' }).data;

	eq([j.id, j.action, j.packages, j.state], [`j${T0}`, 'install', ['nlbwmon'], 'running']);
	ok(index(global.FAKE.system[0], "/usr/bin/apk --progress-fd 3 add '\\''nlbwmon'\\''") > 0, global.FAKE.system[0]);
	// The job's descriptors cover apk itself, also when a feature has an `after` step (#367).
	ok(match(global.FAKE.system[0], /; \{ \/usr\/bin\/apk .*; \} 3>"\$0\/progress" >"\$0\/log" 2>&1; /), 'redirections cover apk');
	ok(match(global.FAKE.system[0], /^sh -c '.*' '\/tmp\/orbo\/packages\/jobs\/j[0-9]+' <\/dev\/null >\/dev\/null 2>&1 &$/), 'detached');

	const again = call('add', { packages: ['nlbwmon'] });

	eq([again.code, again.data.error.kind], [9, 'conflict']);

	// The process writes its pid, progress and exit code.
	const dir = `${JOBS}/j${T0}`;

	// #339: just started, `echo $$ >pid` has created the file but not written it yet.
	global.FAKE.files[`${dir}/pid`] = '';
	eq(call('job', { id: `j${T0}` }).data.state, 'running', 'empty pid file, young job');

	global.FAKE.files[`${dir}/pid`] = '4242\n';
	// The job's shell (#241: by executable): /bin/sh is busybox.
	global.FAKE.links = { '/bin/sh': 'busybox', '/proc/4242/exe': '/bin/busybox' };
	global.FAKE.files[`${dir}/progress`] = '3/6\n';
	global.FAKE.files[`${dir}/log`] = '(1/1) Installing nlbwmon (2025.07.14-r1)\n';
	eq(call('job', { id: `j${T0}` }).data.progress, 0.5);

	// Past the young-job grace (#339), another program's process does not count, whatever its
	// command line says (a reused pid).
	global.FAKE.wall = T0 + 30;
	global.FAKE.links['/proc/4242/exe'] = '/usr/sbin/uhttpd';
	global.FAKE.files['/proc/4242/cmdline'] = 'sh\0-c\0... apk ...';
	eq([call('job', { id: `j${T0}` }).data.state, call('job', { id: `j${T0}` }).data.error], ['failed', 'interrupted']);
	delete global.FAKE.files['/proc/4242/cmdline'];
	global.FAKE.links['/proc/4242/exe'] = '/bin/busybox';
	eq(call('job', { id: `j${T0}` }).data.state, 'running');
	global.FAKE.files[`${dir}/pid`] = '';
	eq([call('job', { id: `j${T0}` }).data.state, call('job', { id: `j${T0}` }).data.error], ['failed', 'interrupted'], 'no pid past the grace');
	global.FAKE.files[`${dir}/pid`] = '4242\n';
	global.FAKE.wall = T0;

	global.FAKE.files[`${dir}/rc`] = '0\n';
	delete global.FAKE.links;
	eq(call('job', { id: `j${T0}` }).data.state, 'done');
	eq(call('status').data.job.state, 'done', 'status shows the last job');
	eq(call('job', { id: 'j1' }).code, 4);
	eq(call('job', { id: '../x' }).data.error.fields, { id: 'bad-value' });
	eq(call('install', { feature: 'nope' }).data.error.fields, { feature: 'unknown' });
});

test('add, remove, upgrade, update', () => {
	global.FAKE.wall = T0 + 100;
	global.FAKE.system = [];

	eq(call('add', { packages: ['nosuch'] }).data.error.fields, { packages: 'not-found' });
	eq(call('add', { packages: ['bad name'] }).data.error.fields, { 'packages.0': 'bad-name' });

	eq(call('remove', { packages: ['orbo'] }).data.error.fields, { 'packages.0': 'not-allowed' });
	eq(call('remove', { packages: ['mwan3'] }).data.error.fields, { 'packages.0': 'not-allowed' });
	eq(call('remove', { packages: ['nano'] }).data.error.fields, { 'packages.0': 'not-found' });

	const r = call('remove', { packages: ['htop'] }).data;

	eq([r.action, r.state], ['remove', 'running']);
	ok(index(global.FAKE.system[0], "apk --progress-fd 3 del '\\''htop'\\''") > 0, global.FAKE.system[0]);

	global.FAKE.files[`${JOBS}/j${T0 + 100}/rc`] = '0\n';
	global.FAKE.wall = T0 + 200;

	const u = call('upgrade', {}).data;

	eq([u.action, u.packages], ['upgrade', []]);
	global.FAKE.files[`${JOBS}/j${T0 + 200}/rc`] = '0\n';
	eq(call('update').data.action, 'update');
});

// apps (#78): netifyd is added without its package scripts, by `install` and by `add`.
test('netifyd is added with --no-scripts', () => {
	global.FAKE.files[`${JOBS}/j${T0 + 201}/rc`] = '0\n';
	global.FAKE.wall = T0 + 300;
	global.FAKE.system = [];
	global.FAKE.sim.netifyd = '(1/1) Installing netifyd (4.4.7-r1)\nAfter this operation, 900 KiB of additional disk space will be used.\n';
	global.FAKE.sim.htop = '(1/1) Installing htop (3.4.1-r1)\n';

	const apk = () => filter(global.FAKE.system, (c) => index(c, 'apk --progress-fd') > 0);
	const j = call('install', { feature: 'netifyd' }).data;

	eq([j.action, j.packages], ['install', ['netifyd']]);
	ok(index(apk()[0], "apk --progress-fd 3 add --no-scripts '\\''netifyd'\\''") > 0, apk()[0]);

	global.FAKE.files[`${JOBS}/j${T0 + 300}/rc`] = '0\n';
	global.FAKE.wall = T0 + 400;
	call('add', { packages: ['netifyd'] });
	ok(index(apk()[1], 'add --no-scripts ') > 0, apk()[1]);

	global.FAKE.files[`${JOBS}/j${T0 + 400}/rc`] = '0\n';
	global.FAKE.wall = T0 + 500;
	call('add', { packages: ['htop'] });
	ok(length(apk()) == 3 && index(apk()[2], 'no-scripts') < 0, 'other packages keep their scripts');
});

// self-update (#225): installed vs feed version of Orbo, the key and its fingerprint.
const ORBO_PEM = `-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEcQ0i3TszdZoUqEY8R7KdK4nXrbrU
BKsmdzQd6aodinuCcoyEUXbBrTZhUrn2nFSfPXvgQeg9BhxNo0rJD+qGKg==
-----END PUBLIC KEY-----`;
const FPR = 'f876b08371c8bb1748764e96b1ce3c40a749b2be8e055e29371907c106315710';

test('self: pure helpers', () => {
	const der = P.pem_der(ORBO_PEM);

	eq([length(der), ord(der, 0), ord(der, 1)], [91, 0x30, 0x59], 'P-256 SubjectPublicKeyInfo');
	eq(P.pem_der('not a key'), null);
	eq(P.parse_sha256(`${FPR}  /tmp/x\n`), FPR);
	eq(P.parse_sha256('sha256sum: /tmp/x: No such file\n'), null);

	const d = P.parse_installed(INSTALLED);

	eq(P.self_view(d, {}, [], false, null, null, null), { installed: '0.5.0-r1', feed: false, key: false });
	eq(P.self_view(d, { orbo: '0.6.0-r1' }, [{ name: 'orbo', url: 'x', orbo: true }], true, FPR, T0, null),
		{ installed: '0.5.0-r1', feed: true, key: true, available: '0.6.0-r1', fingerprint: FPR, lists_at: T0 });
	eq(P.self_view(d, { orbo: '0.5.0-r1' }, [], true, null, null, null).available, null, 'same version is no update');
});

test('self: version from apk, key fingerprint, the last job; upgrade orbo runs as a job', () => {
	global.FAKE.files[`${JOBS}/j${T0 + 500}/rc`] = '0\n';
	global.FAKE.wall = T0 + 600;
	global.FAKE.system = [];

	const base = global.FAKE.popen;
	let der = null;

	global.FAKE.popen = (cmd) => {
		if (cmd == "/usr/bin/apk list --upgradable orbo 2>/dev/null")
			return { out: 'orbo-0.6.0-r1 noarch {feeds/base/orbo} (Apache-2.0) [upgradable from: orbo-0.5.0-r1]\n', rc: 0 };

		if (index(cmd, "sha256sum '/tmp/orbo/packages/orbo-key.der'") == 0) {
			der = global.FAKE.files['/tmp/orbo/packages/orbo-key.der'];
			return { out: `${FPR}  /tmp/orbo/packages/orbo-key.der\n`, rc: 0 };
		}

		return base(cmd);
	};

	let s = call('self').data;

	eq([s.installed, s.available, s.feed, s.key, s.fingerprint ?? null], ['0.5.0-r1', '0.6.0-r1', true, false, null], 'no key file');

	global.FAKE.files['/etc/apk/keys/orbo.pem'] = ORBO_PEM;
	s = call('self').data;
	eq([s.key, s.fingerprint, length(der)], [true, FPR, 91]);
	eq(global.FAKE.files['/tmp/orbo/packages/orbo-key.der'], null, 'temporary DER removed');
	eq(s.job.state, 'done', 'the last job');

	const u = call('upgrade', { packages: ['orbo'] }).data;

	eq([u.action, u.packages, u.state], ['upgrade', ['orbo'], 'running']);
	const cmd = filter(global.FAKE.system, (c) => index(c, 'apk --progress-fd') > 0)[0];

	ok(index(cmd, "apk --progress-fd 3 upgrade '\\''orbo'\\''") > 0, cmd);
	eq(call('self').data.job.id, u.id, 'self follows the running job');

	global.FAKE.files[`${JOBS}/${u.id}/rc`] = '0\n';
	global.FAKE.popen = base;
});

/* install space (#210) */
test('install space: pure estimate', () => {
	const fl = { total: 1000 * 1024, used: 800 * 1024, free: 200 * 1024 };

	eq(P.estimate(100 * 1024, ['a', 'b'], fl), { install: ['a', 'b'], fits: true, needed: 100 * 1024, total: 1000 * 1024, used: 800 * 1024, free: 200 * 1024, percent_now: 80, percent_after: 90 });
	eq(P.estimate(99 * 1024, [], fl).percent_after, 89);
	eq(P.estimate(190 * 1024, [], fl).fits, false, 'needs the 10% margin');
	eq(P.estimate(-50, [], fl).percent_after, 80, 'freed space counts as nothing');
	eq(P.estimate(null, ['a'], fl), { install: ['a'], fits: true, total: 1000 * 1024, used: 800 * 1024, free: 200 * 1024, percent_now: 80 });
	eq(P.estimate(5000, ['a'], null), { install: ['a'], fits: true, needed: 5000 });
	eq(P.parse_info_sizes('htop-3.4.1-r1 installed size:\n180 KiB\n\nnano-8 installed size:\n1024\n'), 180 * 1024 + 1024);
	eq(P.parse_info_sizes('nothing here\n'), null);
	// #280: one index for every architecture: apk info -s lists each build of orbo-tailscale.
	eq(P.parse_info_sizes('kmod-tun-6.18.64-r1 installed size:\n24 KiB\n\n' + join('', map([1, 2, 3, 4], () => 'orbo-tailscale-1.106.3-r1 installed size:\n6077 KiB\n\n'))), (24 + 6077) * 1024);
	eq(P.SPACE_WARN_PCT, 90);
});

test('install space: estimate method', () => {
	global.FAKE.free_kb = 10000;

	const e = call('estimate', { feature: 'nlbwmon' }).data;

	eq([e.needed, e.install, e.total, e.free, e.percent_now, e.percent_after, e.fits], [184 * 1024, ['nlbwmon'], 32768 * 1024, 10000 * 1024, 69, 70, true]);
	eq(call('estimate', { packages: ['nlbwmon'] }).data.needed, 184 * 1024);
	// htop's simulation has no size line: apk info -s gives it.
	eq(call('estimate', { packages: ['htop'] }).data.needed, 180 * 1024);
	eq(call('estimate', { feature: 'nope' }).data.error.fields, { feature: 'unknown' });
	eq(call('estimate', { packages: [] }).data.error.fields, { packages: 'required' });
	eq(call('estimate', { packages: ['nosuch'] }).data.error.fields, { packages: 'not-found' });

	global.FAKE.free_kb = 150;
	eq(call('estimate', { packages: ['nlbwmon'] }).data.fits, false);
	global.FAKE.free_kb = 10000;
});
/* /install space (#210) */

// #221: apk's whole refusal reaches the UI, and cold package lists are fetched once.
test('apk refusals: full message, lists fetched when missing', () => {
	eq(P.apk_error('fetch x\nERROR: unable to select packages:\n  netifyd (no such package):\n    required by: world[netifyd]\n'),
		'ERROR: unable to select packages:\n  netifyd (no such package):\n    required by: world[netifyd]');
	eq(P.apk_error(''), 'apk refused the change');

	const e = call('install', { feature: 'nope' });
	eq(e.data.error.fields, { feature: 'unknown' });

	global.FAKE.files[`${JOBS}/j${T0 + 500}/rc`] = '0\n';
	const bad = call('add', { packages: ['nosuch'] }).data.error;
	ok(index(bad.message, 'nosuch (no such package)') >= 0 && index(bad.message, 'ERROR: unable to select') == 0, bad.message);

	global.FAKE.updated = false;
	eq(call('estimate', { packages: ['coldpkg'] }).data.needed, 10 * 1024);
	eq(global.FAKE.updated, true);
});

// terminal (#202): the feature adds Orbo's orbo-ttyd (#284) without scripts (it has none), so no
// stock ttyd service (a login prompt on the LAN, port 7681) is enabled or started; OpenWrt's ttyd
// counts when it is the one installed.
test('the terminal feature adds orbo-ttyd with --no-scripts; OpenWrt\'s ttyd counts', () => {
	const f = P.feature('terminal');

	eq(P.feature_packages(f, {}), { packages: ['orbo-ttyd'], variant: 'small' });
	eq(P.feature_packages(f, { ttyd: {} }), { packages: ['ttyd'], variant: 'stock' }, 'stock installed');
	eq(P.feature_packages(f, { ttyd: {}, 'orbo-ttyd': {} }), { packages: ['orbo-ttyd'], variant: 'small' }, 'both');

	global.FAKE.files[`${JOBS}/j${T0 + 500}/rc`] = '0\n';
	global.FAKE.wall = T0 + 600;
	global.FAKE.system = [];
	global.FAKE.sim['orbo-ttyd'] = '(1/1) Installing orbo-ttyd (1.7.7-r1)\n';

	const j = call('install', { feature: 'terminal' }).data;

	eq([j.action, j.packages], ['install', ['orbo-ttyd']]);

	const cmd = filter(global.FAKE.system, (c) => index(c, 'apk --progress-fd') > 0)[0];

	ok(index(cmd, "add --no-scripts '\\''orbo-ttyd'\\''") > 0, cmd);
});


// tailscale (#209): Orbo's slim build is what install adds; the OpenWrt package counts when installed;
// a package missing from the feeds is reported `available: false`.
test('Orbo\'s own builds are aarch64 only (#403): OpenWrt\'s packages elsewhere', () => {
	const arm = P.parse_installed('P:libc\nV:1\nA:aarch64_cortex-a53\n\n'), mips = P.parse_installed('P:orbo\nV:1\nA:noarch\n\nP:libc\nV:1\nA:mips_24kc\n\n');
	const term = P.feature('terminal'), ts = P.feature('tailscale');

	eq(P.feature_packages(term, arm), { packages: ['orbo-ttyd'], variant: 'small' });
	eq(P.feature_packages(term, mips), { packages: ['ttyd'], variant: 'stock' });
	eq(P.install_packages(term, { ...mips, ttyd: {} }).packages, ['ttyd']);
	eq(P.install_packages(ts, mips).packages, ['tailscale']);
	// Home Assistant's client is OpenWrt's either way: the plain one, not the TLS alternative.
	eq(P.install_packages(P.feature('mqtt'), mips), { packages: ['mosquitto-client-nossl'], variant: 'small' });

	for (let id in map(P.features(mips, {}, {}), (x) => x.id))
		if (!length(filter(P.feature(id).packages, (p) => match(p, /^orbo-/))))
			eq(P.install_packages(P.feature(id), mips), P.install_packages(P.feature(id), arm), id);


	const f = filter(P.features({ ...mips, ttyd: {} }, {}, {}), (x) => x.id == 'terminal')[0];

	eq([f.installed, f.variant, f.own], [true, 'stock', null], 'no build of Orbo\'s to offer');
});

test('tailscale: orbo-tailscale by default, stock when installed, not in the feeds', () => {
	const f = P.feature('tailscale');

	eq(P.feature_packages(f, {}), { packages: ['orbo-tailscale'], variant: 'small' });
	eq(P.feature_packages(f, { tailscale: {} }), { packages: ['tailscale'], variant: 'stock' }, 'stock installed');
	eq(P.feature_packages(f, { 'orbo-tailscale': {}, tailscale: {} }), { packages: ['orbo-tailscale'], variant: 'small' });
	eq(P.feature_packages(P.feature('nlbwmon'), {}), { packages: ['nlbwmon'] });
	eq(filter(P.features({}, {}, { tailscale: true }), (x) => x.id == 'tailscale')[0], { id: 'tailscale', installed: false, packages: ['orbo-tailscale'], variant: 'small', available: false });

	global.FAKE.wall += 3600;	// past the sizes cache

	let ts = filter(call('features').data.features, (x) => x.id == 'tailscale')[0];

	eq([ts.packages, ts.variant, ts.installed, ts.available], [['orbo-tailscale'], 'small', false, false], 'not in the feeds yet');
	eq(call('install', { feature: 'tailscale' }).data.error.fields, { feature: 'not-found' });

	for (let d in keys(global.FAKE.dirs))
		if (match(d, /\/jobs\/j[0-9]+$/))
			global.FAKE.files[`${d}/rc`] ??= '0\n';

	global.FAKE.sim['orbo-tailscale'] = '(1/2) Installing kmod-tun (6.12.47-r1)\n(2/2) Installing orbo-tailscale (1.106.3-r1)\nAfter this operation, 6 MiB of additional disk space will be used.\n';
	global.FAKE.feed['orbo-tailscale'] = 6 * 1048576;
	global.FAKE.wall += 3600;
	ts = filter(call('features').data.features, (x) => x.id == 'tailscale')[0];
	eq([ts.available, ts.installed_size], [null, 6 * 1048576], 'in the feed: sized');

	const j = call('install', { feature: 'tailscale' }).data;

	eq(j.packages, ['orbo-tailscale']);
	ok(index(global.FAKE.system[-1], "add '\\''orbo-tailscale'\\''") >= 0, 'apk adds the slim build');
	delete global.FAKE.sim['orbo-tailscale'];
	global.FAKE.files[`/tmp/orbo/packages/jobs/${j.id}/rc`] = '0\n';
});

test('home assistant (#258): mqtt counts either client build, mqtt_tls replaces the plain one', () => {
	const mqtt = P.feature('mqtt'), tls = P.feature('mqtt_tls');

	eq(P.feature_packages(mqtt, {}).packages, ['mosquitto-client-nossl']);
	eq(P.feature_packages(mqtt, { 'mosquitto-client-ssl': {} }).packages, ['mosquitto-client-ssl'], 'the TLS build counts');
	eq(P.feature_packages(tls, {}).args, ['mosquitto-client-ssl']);
	eq(P.feature_packages(tls, { 'mosquitto-client-nossl': {}, 'libmosquitto-nossl': {} }).args,
		['mosquitto-client-ssl', '!libmosquitto-nossl', '!mosquitto-client-nossl'], 'apk drops the plain build');
	eq(P.feature_packages(tls, { 'mosquitto-client-ssl': {} }), { packages: ['mosquitto-client-ssl'] }, 'installed');
});

// mesh (#250): wpad-mesh-mbedtls replaces the installed wpad in one transaction, then the Wi-Fi restarts.
test('mesh: replaces the stock wpad', () => {
	const f = P.feature('mesh');

	eq(P.feature_packages(f, { 'wpad-basic-mbedtls': {}, 'hostapd-common': {} }),
		{ packages: ['wpad-mesh-mbedtls'], args: ['wpad-mesh-mbedtls', '!wpad-basic-mbedtls'], replaces: ['wpad-basic-mbedtls'] });
	eq(P.feature_packages(f, {}), { packages: ['wpad-mesh-mbedtls'], args: ['wpad-mesh-mbedtls'], replaces: [] });
	eq(P.feature_packages(f, { 'wpad-mbedtls': {} }), { packages: ['wpad-mbedtls'] }, 'the full wpad has mesh');
	eq(P.feature_packages(f, { 'hostapd-mbedtls': {}, 'wpa-supplicant-mbedtls': {} }).replaces, ['hostapd-mbedtls', 'wpa-supplicant-mbedtls']);
	eq(filter(P.features({ 'wpad-mesh-openssl': {} }, {}, {}), (x) => x.id == 'mesh')[0], { id: 'mesh', installed: true, packages: ['wpad-mesh-openssl'] });

	const F = global.FAKE;

	F.files['/lib/apk/db/installed'] += 'P:wpad-basic-mbedtls\nV:2025.08.26-r1\nI:700000\n\n';
	F.files[`${JOBS}/j${T0 + 500}/rc`] = '0\n';
	F.wall = T0 + 600;
	F.system = [];
	F.sim['wpad-mesh-mbedtls !wpad-basic-mbedtls'] = '(1/2) Purging wpad-basic-mbedtls (2025.08.26-r1)\n(2/2) Installing wpad-mesh-mbedtls (2025.08.26-r1)\nAfter this operation, 300 KiB of additional disk space will be used.\n';

	const j = call('install', { feature: 'mesh' }).data;
	const cmd = filter(F.system, (c) => index(c, 'apk --progress-fd') > 0)[0];

	eq([j.action, j.packages], ['install', ['wpad-mesh-mbedtls']]);
	ok(index(cmd, "add '\\''wpad-mesh-mbedtls'\\'' '\\''!wpad-basic-mbedtls'\\'' && { /sbin/wifi >/dev/null 2>&1; true; }") > 0, cmd);
});

// #310: OpenWrt's ttyd installed (and failing on snapshot): install adds orbo-ttyd next to it; the list
// says what install would add and whether OpenWrt's ttyd can run (libwebsockets 5, #271).
test('terminal (#310): orbo-ttyd next to OpenWrt\'s ttyd; stock_broken with libwebsockets 5', () => {
	const f = P.feature('terminal');
	const stock = { ttyd: { version: '1.7.7-r1' }, 'libwebsockets-full': { version: '4.3.3-r1' } };
	const snap = { ttyd: { version: '1.7.7-r1' }, 'libwebsockets-full23': { version: '5.1.0-r1' } };

	eq(P.install_packages(f, stock), { packages: ['orbo-ttyd'], variant: 'small' });
	eq(P.install_packages(f, {}), { packages: ['orbo-ttyd'], variant: 'small' });
	eq(P.install_packages(P.feature('tailscale'), { tailscale: {} }), { packages: ['tailscale'], variant: 'stock' }, 'only the Terminal prefers its own build');
	eq(P.stock_broken(f, stock), false);
	eq(P.stock_broken(f, snap), true);
	eq(P.stock_broken(f, { 'libwebsockets-mbedtls': { version: '5.0.1' } }), true);
	eq(P.stock_broken(P.feature('tailscale'), snap), false);

	const t = (db, sizes, unavailable) => filter(P.features(db, sizes ?? {}, unavailable ?? {}), (x) => x.id == 'terminal')[0];

	eq(t(stock, { terminal: 900000 }), { id: 'terminal', installed: true, packages: ['ttyd'], variant: 'stock', own: { packages: ['orbo-ttyd'], installed_size: 900000 } });
	eq(t(snap, {}, { terminal: true }), { id: 'terminal', installed: true, packages: ['ttyd'], variant: 'stock', own: { packages: ['orbo-ttyd'], available: false }, stock_broken: true });
	eq(t({ ...snap, 'orbo-ttyd': {} }), { id: 'terminal', installed: true, packages: ['orbo-ttyd'], variant: 'small' }, 'orbo-ttyd installed: nothing more to offer');

	const F = global.FAKE;

	F.files['/lib/apk/db/installed'] += 'P:ttyd\nV:1.7.7-r1\nI:90000\n\nP:libwebsockets-full23\nV:5.1.0-r1\nI:400000\n\n';
	F.files[`${JOBS}/j${T0 + 600}/rc`] = '0\n';
	F.wall = T0 + 700;
	F.system = [];
	F.sim['orbo-ttyd'] = '(1/1) Installing orbo-ttyd (1.7.7-r1)\n';

	const j = call('install', { feature: 'terminal' }).data;
	const cmd = filter(F.system, (c) => index(c, 'apk --progress-fd') > 0)[0];

	eq([j.action, j.packages], ['install', ['orbo-ttyd']]);
	ok(index(cmd, "add --no-scripts '\\''orbo-ttyd'\\''") > 0, cmd);
});

done();
