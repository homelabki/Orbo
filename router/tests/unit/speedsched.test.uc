// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Scheduled speed tests (#397): settings, the crontab line, the verdict (what may and may not be put on
// the provider), the count of low results; then the cron script with the real runner against a fake
// router: allowance, a line in use, a manual test going on, mwan3 or not, one alert per episode, flash.

'use strict';

import { test, eq, ok, done } from 't';
import * as Q from 'orbo.speedsched';
import * as S from 'orbo.speedtest';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const L = (down, up, more) => ({ enabled: true, down_kbit: down * 1000, up_kbit: up * 1000, allow_metered: false, ...(more ?? {}) });
const R = (down, up) => ({ down_bps: down * 1000000, up_bps: up * 1000000 });
const verdict = (l, r, probe, env) => {
	const j = Q.judge(l, r, probe, env ?? {});

	return [j.verdict, j.reason, join('+', j.low)];
};

/* ── pure logic ──────────────────────────────────────────────────────── */

test('config: off without a section, bad values fall back', () => {
	eq(Q.config(null), { enabled: false, frequency: 'daily', day: 'sun', time: '04:00', lines: {} });
	eq(Q.cron_line(Q.config({})), null);

	const c = Q.config({
		speedtest_schedule: { '.type': 'speedtest_schedule', enabled: '1', frequency: 'weekly', day: 'tue', time: '25:00' },
		speedtest_wan: { '.type': 'speedtest_line', iface: 'wan', enabled: '1', down_kbit: '500000', up_kbit: '7' },
		speedtest_x: { '.type': 'speedtest_line', iface: 'a;b', enabled: '1' },
	});

	eq(c.lines, { wan: { enabled: true, down_kbit: 500000, up_kbit: 0, allow_metered: false } });
	eq(Q.cron_line(c), '0 4 * * 2 /usr/libexec/orbo-speedsched run');
	eq(Q.cron_line({ ...c, lines: {} }), null, 'no line to test, no cron line');
});

test('crontab: one line, the others are kept', () => {
	const other = '* * * * * /usr/libexec/orbo-traffic sample\n';
	const a = Q.crontab_merge(other, '5 3 * * * /usr/libexec/orbo-speedsched run');

	eq(a, other + '5 3 * * * /usr/libexec/orbo-speedsched run\n');
	eq(Q.crontab_merge(a, '6 3 * * * /usr/libexec/orbo-speedsched run'), other + '6 3 * * * /usr/libexec/orbo-speedsched run\n');
	eq(Q.crontab_merge(a, null), other);
});

test('check_set: values and fields', () => {
	const base = { enabled: true, frequency: 'daily', day: 'sun', time: '03:30', lines: [] };
	const cfg = Q.config({});

	eq(Q.check_set({}, cfg)[1], { enabled: 'required', frequency: 'bad-value', day: 'bad-value', time: 'bad-value', lines: 'bad-value' });
	eq(Q.check_set(base, cfg)[1], { lines: 'required' });
	eq(Q.check_set({ ...base, enabled: false }, cfg)[1], null);
	eq(Q.check_set({ ...base, lines: [{ iface: 'wan', enabled: true, down_kbit: 5, up_kbit: 0 }] }, cfg)[1], { 'lines.wan.down_kbit': 'out-of-range' });
	eq(Q.check_set({ ...base, lines: [{ iface: '../x', enabled: true }] }, cfg)[1], { lines: 'bad-value' });
	eq(Q.check_set({ ...base, lines: [{ iface: 'wan', enabled: true, down_kbit: 8000 }] }, cfg)[0], {
		speedtest_wan: { '.type': 'speedtest_line', iface: 'wan', enabled: '1', down_kbit: '8000', up_kbit: '0', allow_metered: '0' },
		speedtest_schedule: { '.type': 'speedtest_schedule', enabled: '1', frequency: 'daily', day: 'sun', time: '03:30' },
	});
});

test('judge: thresholds', () => {
	eq(verdict(L(0, 0), R(1, 1)), ['unrated', null, '']);
	eq(verdict(L(100, 20), R(95, 19)), ['ok', null, '']);
	eq(verdict(L(100, 20), R(70, 19)), ['ok', null, '']);
	eq(Q.judge(L(100, 20), R(79, 19), null, {}).good, false, 'neither low nor well again');
	eq(Q.judge(L(100, 20), R(80, 16), null, {}).good, true);
	eq(verdict(L(100, 20), R(69, 19)), ['low', null, 'down']);
	eq(verdict(L(100, 20), R(30, 5)), ['low', null, 'down+up']);
	eq(verdict(L(100, 0), R(95, 1)), ['ok', null, ''], 'only the direction given counts');
});

test('judge: nothing is put on the provider when the router may be the limit', () => {
	const low = R(300, 300), l = L(1000, 300);

	eq(verdict(l, low, { down: { cpu: 97 } }), ['unsure', 'cpu', 'down']);
	eq(verdict(l, low, { down: { cpu: 40 } }), ['low', null, 'down']);
	eq(verdict(l, low, { down: { other_bps: 200000000 } }), ['unsure', 'in-use', 'down']);
	eq(verdict(l, low, { down: { capped: true } }), ['unsure', 'test-limit', 'down']);
	eq(verdict(l, low, null, { wifi: true }), ['unsure', 'wifi', 'down']);

	// The smart queue: its limit explains 300, not 100.
	eq(verdict(l, low, null, { sqm: { down: 320000000, up: 0 } }), ['unsure', 'sqm', 'down']);
	eq(verdict(l, R(100, 300), null, { sqm: { down: 320000000, up: 0 } }), ['low', null, 'down']);
	eq(verdict(l, low, null, { sqm: { down: 1000000000, up: 0 } }), ['low', null, 'down'], 'a limit at the promise explains nothing');

	// A 100 Mbit/s port or cable.
	eq(verdict(l, R(94, 94), null, { link_bps: 100000000 }), ['unsure', 'link', 'down+up']);
	eq(verdict(l, R(30, 290), null, { link_bps: 100000000 }), ['low', null, 'down']);

	// A doubt about one direction does not hide the other.
	eq(verdict(l, R(300, 20), { down: { cpu: 97 }, up: { cpu: 20 } }), ['low', null, 'up']);
});

test('sqm_limits: enabled queues of the line, 0 is no limit', () => {
	const q = [
		{ enabled: '1', interface: 'eth1', download: '90000', upload: '0' },
		{ enabled: '0', interface: 'eth1', download: '10', upload: '10' },
		{ enabled: '1', interface: 'br-lan', download: '10', upload: '10' },
	];

	eq(Q.sqm_limits(q, ['wan', 'eth1']), { down: 90000000, up: 0 });
	eq(Q.sqm_limits([], ['wan']), { down: 0, up: 0 });
});

test('record: alert after three in a row, once, until two good tests in a row', () => {
	const st = Q.check_state(null), l = L(100, 20);
	const low = { verdict: 'low' }, unsure = { verdict: 'unsure' }, good = { verdict: 'ok', good: true }, fair = { verdict: 'ok', good: false };
	const go = (...js) => map(js, (j) => Q.record(st, 'wan', l, j, 1000));

	eq(go(low, low, fair, low, low), [null, null, null, null, null], 'a test that is not low starts again');
	eq(go(unsure, low), [null, 'alert'], 'an unsure test neither counts nor clears');
	eq(go(low, low, unsure, low, low), [null, null, null, null, null], 'not every night');
	eq(go(good, fair, good, low, good), [null, null, null, null, null], 'not well again yet');
	eq(go(good), ['recovered']);
	eq(Q.snapshot(st), { v: 1, lines: {} });
	eq(go(low, low, low), [null, null, 'alert'], 'a new episode');

	eq(Q.record(st, 'wan', L(50, 20), low, 1000), null, 'another promise starts again');
	eq(Q.snapshot(st).lines.wan.low, 1);
});

test('metered: skipped unless allowed, and never past the allowance', () => {
	eq(Q.metered(L(1, 1), null, 0, 5), null);
	eq(Q.metered(L(1, 1), 100, 0, 5), 'allowance');
	eq(Q.metered(L(1, 1, { allow_metered: true }), 100, 90, 5), null);
	eq(Q.metered(L(1, 1, { allow_metered: true }), 100, 96, 5), 'allowance-left');
});

test('probe: busiest core, other traffic', () => {
	const a = S.parse_cpu('cpu  9 9 9 9\ncpu0 100 0 100 800 0 0 0 0 0 0\ncpu1 0 0 0 1000 0 0 0 0 0 0\nintr 1\n');
	const b = S.parse_cpu('cpu0 150 0 150 1700 0 0 0 0 0 0\ncpu1 100 0 100 1050 0 0 750 0 0 0\n');

	eq(a, { cpu0: [200, 1000], cpu1: [0, 1000] });
	eq(S.probe(a, b, 0, 1000000, 500000, 2, false), { cpu: 95, other_bps: 1800000 });
	eq(S.probe({}, {}, null, null, 5, 2, true), { capped: true });
	eq(S.probe({}, {}, 0, 1050000, 1000000, 2, false), { other_bps: 0 }, 'headers are not other traffic');
});

/* ── the script and the plugin ───────────────────────────────────────── */

const DIR = '/tmp/orbo/speedtest', DB = '/etc/orbo/speedsched.json';
const T0 = 1795350000;
const rt = (metric) => [{ target: '0.0.0.0', mask: 0, metric }];

function router() {
	return {
		wall: T0, mono: 5000, mbit: { wan: [95, 19], wan2: [48, 9] }, busy: 0,
		files: {
			'/proc/self/stat': '4242 (ucode) R 1', '/proc/meminfo': 'MemAvailable: 409600 kB\n',
			'/var/run/orbo/clock': '', '/sys/class/net/eth1/speed': '1000\n', '/sys/class/net/eth2/speed': '1000\n',
			'/etc/crontabs/root': '* * * * * /usr/libexec/orbo-traffic sample\n',
		},
		dirs: {}, exec: { '/usr/libexec/orbo-event': true }, sys: [], events: [], sleeps: 0, on_sleep: null,
		ifaces: [
			{ interface: 'wan', up: true, l3_device: 'eth1', device: 'eth1', route: rt(0) },
			{ interface: 'wan2', up: true, l3_device: 'eth2', device: 'eth2', route: rt(20) },
		],
		uciconf: {
			orbo: { speedtest: { '.type': 'speedtest', download_url: 'http://h/__down?bytes={bytes}', upload_url: 'http://h/__up', ping_host: '10.0.2.2' } },
			orbo_notify: {
				main: { '.type': 'notify', enabled: '1' },
				ntfy: { '.type': 'channel', enabled: '1', server: 'https://ntfy.sh', topic: 'x' },
			},
			orbo_allowance: {}, sqm: {},
		},
		bytes: { eth1: 0, eth2: 0 },
	};
}

global.ORBO_SPEEDTEST_TEST = true;
global.ORBO_SPEEDSCHED_TEST = true;
global.FAKE = router();
global.time = () => global.FAKE.wall;
global.clock = () => [int(global.FAKE.mono), 0 + int((global.FAKE.mono - int(global.FAKE.mono)) * 1e9)];

function counters() {
	const F = global.FAKE;

	for (let d, n in F.bytes)
		for (let k in ['rx', 'tx'])
			F.files[`/sys/class/net/${d}/statistics/${k}_bytes`] = `${int(n)}\n`;
}

function pass(secs) {
	const F = global.FAKE;

	F.mono += secs;
	F.bytes.eth1 += F.busy * secs / 8;
	counters();
}

global.sleep = (ms) => {
	const F = global.FAKE;

	pass(ms / 1000);
	F.wall += int(ms / 1000);
	F.sleeps++;

	if (F.on_sleep)
		F.on_sleep(ms);
};

const here = sourcepath(0, true);
const runner = loadfile(here + '/../../libexec/orbo-speedtest')();
const sched = loadfile(here + '/../../libexec/orbo-speedsched')();
const api = loadfile(here + '/../../ucode/orbo-speedtest.uc')()['orbo.speedtest'];

global.system = (cmd) => {
	const F = global.FAKE;
	let m;

	push(F.sys, cmd);

	if (m = match(cmd, /orbo-speedtest run '([a-z0-9]+)' scheduled/)) {
		F.testing = m[1];
		F.max_locks = !!F.dirs[`${DIR}/lock`];
		return runner.main(m[1], true);
	}

	if (m = match(cmd, /^\/usr\/libexec\/orbo-event record '(.*)' >/))
		push(F.events, json(m[1]).key);

	if (index(cmd, '/usr/libexec/orbo-speedsched cron') == 0)
		return sched.cron();

	return 0;
};

function boot() {
	const F = global.FAKE = router();

	F.call = (obj, method) => method == 'dump' ? { interface: F.ifaces } : null;
	F.popen = (cmd) => {
		if (index(cmd, 'for i in') != 0)
			return { out: '', rc: 0 };

		const up = index(cmd, '--post-file') >= 0;
		const bytes = 4 * (up ? length(F.files[`${DIR}/up.bin`]) : +match(cmd, /bytes=([0-9]+)/)[1]);

		F.bytes[F.testing == 'wan' ? 'eth1' : 'eth2'] += bytes * 1.05;
		pass(bytes * 8.0 / (F.mbit[F.testing][up ? 1 : 0] * 1000000));

		return { out: 'rc=0\nrc=0\nrc=0\nrc=0\n', rc: 0 };
	};
	counters();

	return F;
}

function call(method, args) {
	const replies = [];
	const ret = api[method].call({ args: { ...(args ?? {}) }, reply: (data) => push(replies, data) });

	return ret ?? replies[0];
}

const line = (iface, down, up, more) => ({ iface, enabled: true, down_kbit: down * 1000, up_kbit: up * 1000, ...(more ?? {}) });
const plan = (...lines) => call('setSchedule', { enabled: true, frequency: 'daily', day: 'sun', time: '04:10', lines });
const lasts = () => map(call('schedule').lines, (l) => l.last ? [l.last.verdict, l.last.reason] : null);
const queued = () => json(global.FAKE.files['/tmp/orbo/notify/queue.json'] ?? '[]');

function night() {
	global.FAKE.wall += 86400;
	sched.run();
}

test('off by default: nothing runs, no cron line', () => {
	const F = boot(), s = call('schedule');

	eq([s.enabled, s.time, map(s.lines, (l) => [l.iface, l.enabled, l.testable])], [false, '04:00', [['wan', false, true], ['wan2', false, false]]]);
	sched.run();
	eq([F.sys, F.files[`${DIR}/sched.json`]], [[], null]);
	eq(sched.cron(), 0);
	eq(F.files['/etc/crontabs/root'], '* * * * * /usr/libexec/orbo-traffic sample\n');
});

test('setSchedule writes the crontab, off removes the line', () => {
	const F = boot();

	eq(plan(line('wan', 100, 20)).enabled, true);
	eq(F.files['/etc/crontabs/root'], '* * * * * /usr/libexec/orbo-traffic sample\n10 4 * * * /usr/libexec/orbo-speedsched run\n');
	eq(call('setSchedule', { enabled: false, frequency: 'daily', day: 'sun', time: '04:10', lines: [] }).enabled, false);
	eq(F.files['/etc/crontabs/root'], '* * * * * /usr/libexec/orbo-traffic sample\n');

	F.files['/var/run/orbo/apply.json'] = sprintf('%J', { state: 'confirming', deadline: F.mono + 30 });
	eq(plan(line('wan', 100, 20)).error.kind, 'conflict');
});

test('a healthy line: tested, stored as scheduled, nothing on flash', () => {
	const F = boot();

	plan(line('wan', 100, 20));
	night();
	eq(lasts(), [['ok', null], null]);

	const h = call('history').results;

	eq([length(h), h[0].scheduled, h[0].iface], [1, true, 'wan']);
	eq(call('status').state, 'done');
	ok(F.max_locks && !F.dirs[`${DIR}/lock`] && !F.dirs[`${DIR}/sched.lock`], 'one test at a time, locks released');
	eq(F.files[DB], null);
	eq(F.events, ['events.speedtest.done']);
	ok(!length(filter(F.cmds, (c) => index(c, 'mwan3') >= 0)), 'no mwan3 needed');
});

test('a slow line: one alert on the third night, kept over a restart', () => {
	const F = boot();

	plan(line('wan', 200, 20));
	night();
	night();
	eq(queued(), []);
	eq(json(F.files[DB]).lines.wan.low, 2);

	for (let f in keys(F.files))	// restart: RAM is empty
		if (index(f, '/tmp/') == 0)
			delete F.files[f];

	F.dirs = {};
	night();

	const q = queued();

	eq([length(q), q[0].event, q[0].p.plan_down, q[0].p.up], [1, 'speed', 200, null], 'only the low direction');
	ok(q[0].p.down > 85 && q[0].p.down < 96, `${q[0].p.down}`);

	const flash = F.files[DB];

	night();
	night();
	eq([length(queued()), F.files[DB]], [1, flash], 'no second alert, no flash write');
	eq(length(filter(F.events, (e) => e == 'events.speedtest.slow')), 1);
	eq(call('schedule').lines[0].low, 3);

	F.mbit.wan[0] = 190;
	night();
	night();
	eq([F.files[DB], F.events[-1]], [null, 'events.speedtest.recovered']);
});

test('a smart queue slower than the promise is named, never the provider', () => {
	const F = boot();

	F.uciconf.sqm.q = { '.type': 'queue', enabled: '1', interface: 'eth1', download: '98000', upload: '0' };
	plan(line('wan', 200, 20));

	for (let i = 0; i < 4; i++)
		night();

	eq([lasts()[0], queued(), F.files[DB]], [['unsure', 'sqm'], [], null]);
});

test('a data allowance: skipped unless allowed', () => {
	const F = boot();

	F.uciconf.orbo_allowance.wan = { '.type': 'uplink', enabled: '1', limit_mb: '50000', reset_day: '1' };
	plan(line('wan', 100, 20));
	eq(call('schedule').lines[0].metered, true);
	night();
	eq([lasts()[0], length(call('history').results)], [['skipped', 'allowance'], 0]);

	plan(line('wan', 100, 20, { allow_metered: true }));
	night();
	eq(lasts()[0], ['ok', null]);

	F.files['/tmp/orbo/allowance/state.json'] = sprintf('%J', { v: 1, uplinks: { wan: { used: 49990000000 } } });
	night();
	eq(lasts()[0], ['skipped', 'allowance-left']);
});

test('several lines: mwan3 holds each test on its line; without it only the main one', () => {
	const F = boot();

	plan(line('wan', 100, 20), line('wan2', 50, 10));
	night();
	eq(lasts(), [['ok', null], ['skipped', 'mwan3']]);

	F.exec['/usr/sbin/mwan3'] = true;
	F.cmds = [];
	night();
	eq(lasts(), [['ok', null], ['ok', null]]);

	const rounds = filter(F.cmds, (c) => index(c, 'for i in') == 0);

	eq(length(filter(rounds, (c) => !match(c, /mwan3 use wan2? /))), 0);

	F.ifaces[1].up = false;
	night();
	eq(lasts()[1], ['skipped', 'down']);
});

test('a line in use waits, then is skipped; a manual test is never doubled', () => {
	const F = boot();

	F.busy = 40000000;
	plan(line('wan', 100, 20));
	night();
	eq([lasts()[0], length(call('history').results)], [['skipped', 'in-use'], 0]);

	F.on_sleep = (ms) => { if (ms > 60000) F.busy = 0; };
	night();
	eq(lasts()[0], ['ok', null], 'tested once the line is quiet');

	// A manual test: its runner is alive.
	F.on_sleep = null;
	F.dirs[`${DIR}/lock`] = F.wall + 86400;
	F.links = { '/proc/77/exe': '/usr/bin/ucode' };
	F.files[`${DIR}/state.json`] = sprintf('%J', { state: 'running', pid: 77 });

	const n = length(call('history').results);

	F.on_sleep = () => { F.dirs[`${DIR}/lock`] = F.wall; };
	night();
	eq([lasts()[0], length(call('history').results)], [['skipped', 'running'], n]);
	eq(call('start').error.kind, 'conflict');
});

test('turned off while waiting: no test', () => {
	const F = boot();

	F.busy = 40000000;
	plan(line('wan', 100, 20));
	F.on_sleep = (ms) => { F.busy = 0; F.uciconf.orbo.speedtest_schedule.enabled = '0'; };
	night();
	eq(call('history').results, []);
});

test('a clock that was never set: no test', () => {
	const F = boot();

	plan(line('wan', 100, 20));
	delete F.files['/var/run/orbo/clock'];
	F.mono = 100;
	night();
	eq(lasts()[0], ['skipped', 'clock']);
});

done();
