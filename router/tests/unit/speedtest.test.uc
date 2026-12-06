// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of the speed test logic (router/lib/orbo/speedtest.uc, #61): settings, lines, command
// lines, ping parsing, throughput, request sizes, the bufferbloat grade, history and the status view.

'use strict';

import { test, eq, ok, done } from 't';
import * as S from 'orbo.speedtest';
import * as E from 'orbo.events';
import { sh_quote } from 'orbo.files';

/* ── settings ────────────────────────────────────────────────────────── */

test('settings default to the documented server, persistence off', () => {
	const s = S.settings(null);

	eq(s.download_url, 'https://speed.cloudflare.com/__down?bytes={bytes}');
	eq(s.upload_url, 'https://speed.cloudflare.com/__up');
	eq(s.ping_host, '1.1.1.1');
	eq([s.duration, s.streams, s.limit_mb, s.persist, s.db], [10, 4, 1000, false, '/etc/orbo/speedtest.json']);
});

test('settings take valid values and clamp numbers', () => {
	const s = S.settings({
		download_url: 'http://10.0.2.2:8080/__down?bytes={bytes}', upload_url: 'http://10.0.2.2:8080/__up',
		ping_host: '10.0.2.2', duration: '4', streams: '20', limit_mb: '5', persist: '1', db: '/etc/orbo/st.json',
	});

	eq(s.download_url, 'http://10.0.2.2:8080/__down?bytes={bytes}');
	eq(s.ping_host, '10.0.2.2');
	eq([s.duration, s.streams, s.limit_mb, s.persist, s.db], [4, 8, 10, true, '/etc/orbo/st.json']);
});

test('settings refuse unsafe values', () => {
	const s = S.settings({
		download_url: "https://x.example/'; reboot; '", upload_url: 'ftp://x.example/', ping_host: '-f; reboot',
		duration: 'ten', db: '/etc/../tmp/x',
	});

	eq(s.download_url, S.DEFAULTS.download_url);
	eq(s.upload_url, S.DEFAULTS.upload_url);
	eq(s.ping_host, S.DEFAULTS.ping_host);
	eq(s.duration, 10);
	eq(s.db, S.DEFAULTS.db);
	eq(S.settings({ db: '/tmp/x.json' }).db, S.DEFAULTS.db);
});

test('url helpers', () => {
	eq(S.url_host('https://speed.cloudflare.com/__down?bytes=1'), 'speed.cloudflare.com');
	eq(S.url_host('http://10.0.2.2:8080/x'), '10.0.2.2');
	eq(S.download_url('https://h/__down?bytes={bytes}', 1048576), 'https://h/__down?bytes=1048576');
	eq(S.download_url('http://h/big.bin', 5), 'http://h/big.bin');
	eq(sh_quote("a'b"), "'a'\\''b'");
});

/* ── lines ───────────────────────────────────────────────────────────── */

const DUMP = { interface: [
	{ interface: 'lan', up: true, l3_device: 'br-lan', route: [] },
	{ interface: 'wan2', up: true, l3_device: 'eth2', metric: 20, route: [{ target: '0.0.0.0', mask: 0, metric: 0 }] },
	{ interface: 'wan', up: true, l3_device: 'eth1', metric: 10, route: [{ target: '0.0.0.0', mask: 0 }] },
	{ interface: 'wan6', up: true, l3_device: 'eth1', route: [{ target: '::', mask: 0 }] },
	{ interface: 'wwan', up: false, l3_device: 'phy0-sta0', route: [{ target: '0.0.0.0', mask: 0 }] },
] };

test('wan lines: up, IPv4 default route, lowest metric first', () => {
	eq(S.wan_lines(DUMP), [
		{ iface: 'wan', device: 'eth1', primary: true },
		{ iface: 'wan2', device: 'eth2', primary: false },
	]);
	eq(S.wan_lines(null), []);
});

test('pick a line', () => {
	const l = S.wan_lines(DUMP);

	eq(S.pick_line(l, '', false), [l[0], null]);
	eq(S.pick_line(l, 'wan', false), [l[0], null]);
	eq(S.pick_line(l, 'wan2', true), [l[1], null]);
	eq(S.pick_line(l, 'wan2', false), [null, { iface: 'not-allowed' }], 'backup line needs mwan3');
	eq(S.pick_line(l, 'lan', true), [null, { iface: 'not-found' }]);
	eq(S.pick_line([], '', true), [null, { iface: 'none' }]);
});

test('sqm on the line', () => {
	const line = { iface: 'wan', device: 'eth1' };

	ok(S.sqm_on([{ '.type': 'queue', enabled: '1', interface: 'eth1' }], line));
	ok(S.sqm_on([{ '.type': 'queue', enabled: '1', interface: 'wan' }], line));
	ok(!S.sqm_on([{ '.type': 'queue', enabled: '0', interface: 'eth1' }], line));
	ok(!S.sqm_on([{ '.type': 'queue', enabled: '1', interface: 'eth2' }], line));
	ok(!S.sqm_on(null, line));
});

/* ── command lines ───────────────────────────────────────────────────── */

test('round command: parallel requests, one status line each', () => {
	const primary = { iface: 'wan', device: 'eth1', primary: true };

	eq(S.round_cmd('https://h/__down?bytes=100', 2, primary, null, 15),
		"for i in 1 2; do (uclient-fetch -q -T 15 -O /dev/null 'https://h/__down?bytes=100' >/dev/null 2>&1; echo \"rc=$?\") & done; wait");
	eq(S.round_cmd('https://h/__up', 1, { iface: 'wan2', device: 'eth2', primary: false }, '/tmp/orbo/speedtest/up.bin', 15),
		"for i in 1; do (/usr/sbin/mwan3 use wan2 uclient-fetch -q -T 15 -O /dev/null --post-file='/tmp/orbo/speedtest/up.bin' 'https://h/__up' >/dev/null 2>&1; echo \"rc=$?\") & done; wait");
	eq(S.round_ok('rc=0\nrc=4\nrc=0\n'), 2);
	eq(S.round_ok(null), 0);
});

test('ping command', () => {
	eq(S.ping_cmd('1.1.1.1', 5, { primary: true }), "ping -c 5 -W 2 '1.1.1.1'");
	eq(S.ping_cmd('1.1.1.1', 12, { primary: false, device: 'eth2' }, 12), "ping -I eth2 -c 12 -W 2 -w 12 '1.1.1.1'");
});

/* ── measurements ────────────────────────────────────────────────────── */

const PING = `PING 1.1.1.1 (1.1.1.1): 56 data bytes
64 bytes from 1.1.1.1: seq=0 ttl=57 time=8.412 ms
64 bytes from 1.1.1.1: seq=1 ttl=57 time=7.9 ms
64 bytes from 1.1.1.1: seq=2 ttl=57 time=12 ms

--- 1.1.1.1 ping statistics ---
3 packets transmitted, 3 packets received, 0% packet loss
round-trip min/avg/max = 7.900/9.437/12.000 ms
`;

test('parse ping and latency', () => {
	eq(S.parse_ping(PING), [8.412, 7.9, 12]);
	eq(S.parse_ping('ping: sendto: Network unreachable'), []);
	eq(S.median([3, 1, 2]), 2);
	eq(S.median([4, 1, 2, 3]), 2.5);
	eq(S.median([]), null);
	eq(S.latency([8.412, 7.9, 12]), { ms: 8.4, jitter: 2.3 });
	eq(S.latency([]), null);
	eq(S.loaded_latency([1, 40, 44]), { ms: 42, jitter: 4 }, 'the first ping went out before the load');
	eq(S.loaded_latency([9]), { ms: 9, jitter: 0 });
});

test('throughput leaves out the first round when the rest cover a second', () => {
	eq(S.throughput([{ bytes: 1000000, secs: 1 }, { bytes: 25000000, secs: 2 }]), 100000000);
	eq(S.throughput([{ bytes: 1000000, secs: 0.2 }, { bytes: 1000000, secs: 0.2 }]), 40000000, 'too short: all rounds');
	eq(S.throughput([]), 0);
});

test('request size aims at two-second rounds within the limits', () => {
	const lim = S.CHUNK.down;

	eq(S.next_chunk(262144, 0.25, 9, 1e9, 4, lim), 2097152, 'grows 8x at most');
	eq(S.next_chunk(4194304, 4, 9, 1e9, 4, lim), 2097152, 'too slow: halves');
	eq(S.next_chunk(1048576, 0.01, 9, 1e9, 4, lim), 8388608, 'instant: 8x');
	eq(S.next_chunk(1048576, 1, 0.5, 1e9, 4, lim), 524288, 'phase almost over');
	eq(S.next_chunk(1048576, 1, 9, 400000, 4, lim), 100000, 'byte limit, shared by the streams');
	eq(S.next_chunk(1048576, 1, 9, 1000, 4, lim), lim.lo);
	eq(S.next_chunk(52428800, 0.1, 9, 1e12, 4, lim), lim.hi);
});

test('upload request size follows available memory', () => {
	eq(S.upload_cap('MemTotal: 1000000 kB\nMemAvailable:     409600 kB\n', 4), 8388608, 'capped at 8 MiB');
	eq(S.upload_cap('MemAvailable: 51200 kB\n', 4), 1310720);
	eq(S.upload_cap('MemAvailable: 100 kB\n', 4), S.CHUNK.up.lo);
	eq(S.upload_cap(null, 4), 1638400, 'unknown: assumes 64 MiB');
});

test('bufferbloat grade A to F', () => {
	eq(map([0, 4, 29.9, 30, 59, 60, 86, 199, 200, 399, 400, 5000], S.grade), ['A', 'A', 'A', 'B', 'B', 'C', 'C', 'C', 'D', 'D', 'F', 'F']);
	eq(S.grade(null), null);
});

test('result from a run', () => {
	const r = S.make_result({
		ts: 1795350000, line: { iface: 'wan', device: 'eth1', primary: true }, server: 'speed.cloudflare.com',
		sqm: false, duration: 10,
		down: { bps: 941000000, bytes: 1100000000 }, up: { bps: 321000000, bytes: 390000000 },
		idle: [8, 8, 7.5, 8.5, 8], loaded_down: [8, 90, 94, 98], loaded_up: [9, 30, 31],
	});

	eq(r, {
		ts: 1795350000, iface: 'wan', device: 'eth1', server: 'speed.cloudflare.com', sqm: false, duration: 10,
		down_bps: 941000000, up_bps: 321000000, bytes: 1490000000,
		idle_ms: 8, jitter_ms: 0.5, loaded_down_ms: 94, loaded_up_ms: 30.5, loaded_ms: 94, bloat_ms: 86, grade: 'C',
	});

	// No ping answers (ICMP blocked): speeds only, no grade.
	const n = S.make_result({ ts: 1, line: { iface: 'wan', device: 'eth1' }, down: { bps: 5, bytes: 1 }, up: { bps: 6, bytes: 2 } });

	eq([n.grade, n.idle_ms, n.loaded_ms, n.bytes], [null, null, null, 3]);
});

/* ── history ─────────────────────────────────────────────────────────── */

test('history: newest first, bounded, invalid entries dropped', () => {
	const mk = (ts) => ({ ts, iface: 'wan', down_bps: 1, up_bps: 1 });
	let h = [];

	for (let i = 1; i <= S.MAX_HISTORY + 5; i++)
		h = S.history_add(h, mk(i));

	eq(length(h), S.MAX_HISTORY);
	eq(h[0].ts, S.MAX_HISTORY + 5);
	eq(S.check_history({ v: 1, results: [mk(1), { ts: 'x' }, mk(3)] }), [mk(3), mk(1)]);
	eq(S.check_history('garbage'), []);
	eq(S.snapshot([mk(2)]), { v: 1, results: [mk(2)] });
});

/* ── status ──────────────────────────────────────────────────────────── */

test('progress by phase', () => {
	eq(S.progress('starting', 0), 0);
	eq(S.progress('latency', 1), 15);
	eq(S.progress('download', 0.5), 36);
	eq(S.progress('upload', 2), 100);
	eq(S.progress('nope', 1), 0);
});

test('estimate from the last result, else the limit', () => {
	const cfg = S.settings(null);

	eq(S.estimate(cfg, null), { bytes: 2000000000, basis: 'limit' });
	eq(S.estimate(cfg, { down_bps: 100000000, up_bps: 20000000 }), { bytes: 157500000, basis: 'last' });
	eq(S.estimate(cfg, { down_bps: 10000000000, up_bps: 10000000000 }), { bytes: 2100000000, basis: 'last' }, 'capped');
});

test('running: lock, process, grace', () => {
	const yes = (pid) => true, no = (pid) => false;

	ok(!S.running({ state: 'running' }, null, yes, 100), 'no lock');
	ok(S.running({ state: 'running' }, 100, no, 110), 'starting, within the grace');
	ok(!S.running({ state: 'running' }, 100, no, 100 + S.START_GRACE + 1), 'never started');
	ok(S.running({ pid: 42 }, 100, yes, 150));
	ok(!S.running({ pid: 42 }, 100, no, 150), 'process gone');
	ok(!S.running({ pid: 42 }, 100, yes, 100 + S.RUN_MAX + 1), 'too old');
});

test('status view', () => {
	const cfg = S.settings(null);
	const last = { ts: 5, iface: 'wan', down_bps: 8000000, up_bps: 8000000 };

	eq(S.view(null, false, null, cfg), { state: 'idle', progress: 0, server: 'speed.cloudflare.com', estimate: { bytes: 2000000000, basis: 'limit' } });

	const run = S.view({ state: 'running', phase: 'download', progress: 30, started: 100, iface: 'wan', pid: 7, live: { down_bps: 5 } }, true, last, cfg);

	eq([run.state, run.phase, run.progress, run.started, run.iface, run.live, run.last, run.pid], ['running', 'download', 30, 100, 'wan', { down_bps: 5 }, last, null]);

	const dead = S.view({ state: 'running', phase: 'upload', progress: 70, live: {} }, false, null, cfg);

	eq([dead.state, dead.error, dead.phase, dead.live], ['failed', 'interrupted', null, null]);

	eq(S.view({ state: 'done', progress: 99, finished: 130 }, false, last, cfg).progress, 100);
	eq(S.view({ state: 'failed', error: 'unreachable' }, false, null, cfg).error, 'unreachable');
	eq(S.view({ state: 'failed', error: 'weird' }, false, null, cfg).error, null);
});

test('events', () => {
	eq(S.event_of('done', { iface: 'wan', down_bps: 932400000, up_bps: 318000000, grade: 'A' }), {
		type: 'system', severity: 'info', key: 'events.speedtest.done', iface: 'wan',
		params: { iface: 'wan', down: 932.4, up: 318, grade: 'A' },
	});
	eq(S.event_of('done', { iface: 'wan', down_bps: 1, up_bps: 1 }).params.grade, '-');
	eq(S.event_of('cancelled', null), null);
	eq(S.event_failed('wan', 'unreachable').params, { iface: 'wan', reason: 'unreachable' });

	// The event log (#63) accepts both.
	ok(E.normalize({ ...S.event_of('done', { iface: 'wan', down_bps: 932400000, up_bps: 318000000, grade: 'A' }), ts: 1 }));
	ok(E.normalize({ ...S.event_failed('wan', 'unreachable'), ts: 1 }));
});

done();
