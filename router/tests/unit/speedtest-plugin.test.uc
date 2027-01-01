// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives the rpcd plugin (router/ucode/orbo-speedtest.uc) and the one-shot runner
// (router/libexec/orbo-speedtest) against fake files, ubus, ping and uclient-fetch (#61): start
// launches one detached run and refuses a second, status follows the progress, a run produces a
// result, history and an event, cancel stops it, persistence is off by default.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const DIR = '/tmp/orbo/speedtest';
const DB = '/etc/orbo/speedtest.json';
const T0 = 1795350000;

const DUMP = { interface: [
	{ interface: 'lan', up: true, l3_device: 'br-lan', route: [] },
	{ interface: 'wan', up: true, l3_device: 'eth1', route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.0.2.2' }] },
	{ interface: 'wan2', up: true, l3_device: 'eth2', metric: 20, route: [{ target: '0.0.0.0', mask: 0 }] },
] };

function pings(ms) {
	return join('', map(ms, (t, i) => `64 bytes from 10.0.2.2: seq=${i} ttl=255 time=${t} ms\n`));
}

/**
 * A router: a 100 Mbit/s down, 20 Mbit/s up line. Every round of requests moves the monotonic
 * clock by the time its bytes take; ping answers in 8 ms idle, more under load.
 */
function router() {
	const F = {
		wall: T0,
		mono: 1000,
		files: { '/proc/self/stat': '4242 (ucode) R 1', '/proc/meminfo': 'MemAvailable: 409600 kB\n' },
		dirs: {},
		exec: { '/usr/libexec/orbo-event': true },
		uciconf: {
			orbo: {
				main: { '.type': 'orbo' },
				speedtest: { '.type': 'speedtest', download_url: 'http://10.0.2.2:8080/__down?bytes={bytes}', upload_url: 'http://10.0.2.2:8080/__up', ping_host: '10.0.2.2', persist: '0' },
			},
			sqm: { eth1: { '.type': 'queue', enabled: '1', interface: 'eth1' } },
		},
		cmds: [],
		system: [],
		events: [],
		down_bps: 100000000,
		up_bps: 20000000,
		reachable: true,
		cancel_after: null,	// rounds
		rounds: 0,
	};

	F.call = (obj, method) => obj == 'network.interface' && method == 'dump' ? DUMP : null;
	F.popen = (cmd) => {
		if (index(cmd, 'ping ') == 0)
			return { out: pings([8, 8.2, 7.8, 8, 8.4]), rc: 0 };

		if (index(cmd, 'for i in') == 0) {
			F.rounds++;

			if (F.cancel_after != null && F.rounds >= F.cancel_after)
				F.files[`${DIR}/cancel`] = '1\n';

			const n = length(split(match(cmd, /for i in ([0-9 ]+);/)[1], ' '));

			if (!F.reachable)
				return { out: join('', map(split(match(cmd, /for i in ([0-9 ]+);/)[1], ' '), () => 'rc=4\n')), rc: 0 };

			let bytes;

			if (index(cmd, '--post-file') >= 0)
				bytes = length(F.files[`${DIR}/up.bin`]);
			else
				bytes = +match(cmd, /bytes=([0-9]+)/)[1];

			F.mono += n * bytes * 8.0 / (index(cmd, '--post-file') >= 0 ? F.up_bps : F.down_bps) + 0.05;

			return { out: join('', map(split(match(cmd, /for i in ([0-9 ]+);/)[1], ' '), () => 'rc=0\n')), rc: 0 };
		}

		return null;
	};

	return F;
}

global.FAKE = router();
global.ORBO_SPEEDTEST_TEST = true;
global.time = () => global.FAKE.wall;
global.clock = (mono) => {
	const m = global.FAKE.mono;

	return [int(m), int((m - int(m)) * 1e9)];
};
global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	// Loaded pings in the background: answers slow down under load.
	const bg = match(cmd, /^ping .* >([^ ]+) 2>&1/);

	if (bg)
		F.files[bg[1]] = pings([8, 30, 32, 34, 31]);

	const ev = match(cmd, /^\/usr\/libexec\/orbo-event record '(.*)' >/);

	if (ev) {
		push(F.events, json(ev[1]));
		// A reader polls at any moment: what it would see while the event is written.
		F.at_event = [json(F.files[`${DIR}/state.json`]).state, !!F.dirs[`${DIR}/lock`]];
	}

	return 0;
};

const here = sourcepath(0, true);
const runner = loadfile(here + '/../../libexec/orbo-speedtest')();
const api = loadfile(here + '/../../ucode/orbo-speedtest.uc')()['orbo.speedtest'];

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

/** What the detached process would do: the runner, with the interface the plugin passed. */
function run_launched() {
	const cmd = global.FAKE.system[length(global.FAKE.system) - 1];
	const m = match(cmd, /^\/usr\/libexec\/orbo-speedtest run '([a-z0-9_]+)' <\/dev\/null >\/dev\/null 2>&1 &$/);

	ok(m, `launch command: ${cmd}`);
	return runner.main(m?.[1]);
}

const alive = (on) => {
	// The runner is a ucode script (#241: by executable, not cmdline).
	global.FAKE.links ??= {};

	if (on)
		global.FAKE.links['/proc/4242/exe'] = '/usr/bin/ucode';
	else
		delete global.FAKE.links['/proc/4242/exe'];
};

/* ── tests ───────────────────────────────────────────────────────────── */

test('idle before any run: estimate from the limit, server host', () => {
	const s = call('status').data;

	eq(s, { state: 'idle', progress: 0, server: '10.0.2.2', estimate: { bytes: 2000000000, basis: 'limit' } });
	eq(call('history').data, { results: [] });
});

test('start launches one detached run and returns at once', () => {
	const s = call('start').data;

	eq([s.state, s.phase, s.progress, s.started, s.iface], ['running', 'starting', 0, T0, 'wan']);
	eq(length(global.FAKE.system), 1);
	ok(global.FAKE.dirs[`${DIR}/lock`], 'lock taken');

	const again = call('start');

	eq(again.code, 9);
	eq(again.data.error.kind, 'conflict', 'a second concurrent run is refused');
	eq(length(global.FAKE.system), 1, 'nothing launched');
});

test('the run measures, stores and records an event', () => {
	alive(true);
	global.FAKE.wall = T0 + 1;
	eq(run_launched(), 0);
	alive(false);

	ok(!global.FAKE.dirs[`${DIR}/lock`], 'lock released');
	eq(global.FAKE.at_event, ['running', true], 'the last state comes with the lock, after everything else');
	ok(global.FAKE.files[`${DIR}/up.bin`] == null, 'upload payload removed');

	const s = call('status').data;

	eq([s.state, s.progress, s.phase, s.iface], ['done', 100, null, 'wan']);

	const r = s.last;

	ok(r.down_bps > 90000000 && r.down_bps <= 100000000, `download ${r.down_bps}`);
	ok(r.up_bps > 18000000 && r.up_bps <= 20000000, `upload ${r.up_bps}`);
	eq([r.iface, r.device, r.server, r.sqm, r.idle_ms, r.loaded_down_ms, r.loaded_up_ms, r.bloat_ms, r.grade],
		['wan', 'eth1', '10.0.2.2', true, 8, 31.5, 31.5, 23.5, 'A']);
	ok(r.bytes > 100000000 && r.bytes < 200000000, `bytes ${r.bytes}`);
	eq(s.estimate.basis, 'last');

	eq(call('history').data.results, [r]);
	eq(global.FAKE.files[DB], null, 'nothing on flash by default');

	eq(length(global.FAKE.events), 1);
	eq(global.FAKE.events[0].key, 'events.speedtest.done');
	eq(global.FAKE.events[0].params.grade, 'A');

	// The transfers: parallel streams, ping alongside on the primary line (no -I, no mwan3).
	ok(length(filter(global.FAKE.cmds, (c) => index(c, 'for i in 1 2 3 4;') == 0 && index(c, 'mwan3') < 0)) > 4);
	eq(length(filter(global.FAKE.system, (c) => index(c, 'ping -c 12 -W 2 -w 12 ') == 0)), 2);
});

test('start validates the line', () => {
	eq(call('start', { iface: 'lan' }).data.error.fields, { iface: 'not-found' });
	eq(call('start', { iface: 'wan2' }).data.error.fields, { iface: 'not-allowed' }, 'backup line without mwan3');
	eq(call('start', { iface: 'a b' }).data.error.fields, { iface: 'bad-value' });
});

test('a backup line runs through mwan3', () => {
	global.FAKE.exec['/usr/sbin/mwan3'] = true;
	global.FAKE.cmds = [];
	global.FAKE.wall = T0 + 100;

	eq(call('start', { iface: 'wan2' }).data.iface, 'wan2');
	alive(true);
	eq(run_launched(), 0);
	alive(false);
	ok(length(filter(global.FAKE.cmds, (c) => index(c, '/usr/sbin/mwan3 use wan2 uclient-fetch') >= 0)) > 0);
	ok(length(filter(global.FAKE.cmds, (c) => index(c, 'ping -I eth2 ') == 0)) == 1);

	const h = call('history', { limit: 1 }).data.results;

	eq([length(h), h[0].iface, h[0].sqm], [1, 'wan2', false]);
	eq(length(call('history').data.results), 2);
	eq(call('history', { limit: 99 }).data.error.fields, { limit: 'out-of-range' });
	delete global.FAKE.exec['/usr/sbin/mwan3'];
});

test('unreachable server: failed with an event', () => {
	global.FAKE.reachable = false;
	global.FAKE.events = [];
	call('start');
	alive(true);
	eq(run_launched(), 1);
	alive(false);

	const s = call('status').data;

	eq([s.state, s.error], ['failed', 'unreachable']);
	eq(global.FAKE.events[0].key, 'events.speedtest.failed');
	eq(length(call('history').data.results), 2, 'no result stored');
	global.FAKE.reachable = true;
});

test('cancel stops the run between rounds', () => {
	global.FAKE.events = [];
	global.FAKE.rounds = 0;
	global.FAKE.cancel_after = 2;
	call('start');
	alive(true);
	eq(run_launched(), 1);
	alive(false);
	eq(call('status').data.state, 'cancelled');
	eq(global.FAKE.events, [], 'no event for a cancelled run');
	ok(global.FAKE.files[`${DIR}/cancel`] == null, 'cancel flag cleared');
	global.FAKE.cancel_after = null;

	// cancel through the API writes the flag while a run is going.
	call('start');
	alive(true);
	global.FAKE.files[`${DIR}/state.json`] = sprintf('%J', { state: 'running', pid: 4242, started: T0 });
	eq(call('cancel').data.state, 'running');
	ok(global.FAKE.files[`${DIR}/cancel`] != null);
	alive(false);
});

test('a run that died does not block the next one', () => {
	// state says running, the process is gone: status reports it, start takes over the lock.
	eq([call('status').data.state, call('status').data.error], ['failed', 'interrupted']);

	const s = call('start').data;

	eq(s.state, 'running');
	alive(true);
	eq(run_launched(), 0);
	alive(false);
});

test('persistence: off by default, on writes the history, off deletes it', () => {
	const st = call('settings').data;

	eq([st.persist, st.db, st.server, st.duration, st.streams, st.limit_mb, st.mwan3], [false, DB, '10.0.2.2', 10, 4, 1000, false]);
	eq(st.lines, [{ iface: 'wan', device: 'eth1', primary: true }, { iface: 'wan2', device: 'eth2', primary: false }]);

	eq(call('configure', {}).data.error.fields, { persist: 'required' });

	eq(call('configure', { persist: true }).data.persist, true);
	eq(global.FAKE.uciconf.orbo.speedtest.persist, '1');
	eq(length(json(global.FAKE.files[DB]).results), 3);

	// After a reboot (RAM empty) the flash copy is the history, and the next run adds to it.
	delete global.FAKE.files[`${DIR}/history.json`];
	delete global.FAKE.files[`${DIR}/state.json`];
	eq(length(call('history').data.results), 3);
	global.FAKE.wall = T0 + 1000;
	call('start');
	alive(true);
	run_launched();
	alive(false);
	eq(length(json(global.FAKE.files[DB]).results), 4);
	eq(length(call('history').data.results), 4);

	eq(call('configure', { persist: false }).data.persist, false);
	eq(global.FAKE.files[DB], null, 'flash file removed');
});

done();
