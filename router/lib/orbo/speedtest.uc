// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Speed test (#61): pure logic shared by the rpcd plugin (router/ucode/orbo-speedtest.uc) and the
// one-shot runner (router/libexec/orbo-speedtest). No I/O here (claim() gets fs from its caller): settings, command lines, parsers,
// throughput and latency aggregation, the bufferbloat grade, history and the status view.
//
// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function` declarations.

'use strict';

import { files, sh_quote } from 'orbo.files';

/** Where the runner keeps its state, progress and the RAM history. */
const DIR = '/tmp/orbo/speedtest';

/**
 * Defaults of the `orbo.speedtest` UCI section. The server is, with the portal check, an exception to "no runtime
 * external requests" (docs/api.md): it is contacted only by a test the user started or scheduled (#397).
 */
const DEFAULTS = {
	download_url: 'https://speed.cloudflare.com/__down?bytes={bytes}',
	upload_url: 'https://speed.cloudflare.com/__up',
	ping_host: '1.1.1.1',
	duration: 10,
	streams: 4,
	limit_mb: 1000,
	persist: false,
	db: '/etc/orbo/speedtest.json',
};

const LIMITS = {
	duration: [3, 30],
	streams: [1, 8],
	limit_mb: [10, 10000],
};

/** Results kept in RAM and on flash, newest first. */
const MAX_HISTORY = 30;

/** Bufferbloat grade by extra latency under load (ms), A to F. */
const GRADES = [[30, 'A'], [60, 'B'], [200, 'C'], [400, 'D']];

/** Per-request sizes (bytes). Upload requests are held in RAM by uclient-fetch: see upload_cap(). */
const CHUNK = {
	down: { first: 262144, lo: 65536, hi: 52428800 },
	up: { first: 262144, lo: 65536, hi: 8388608 },
};

/** A round (one request per stream, in parallel) aims to take this long, in seconds. */
const ROUND_TARGET = 2;

/** Idle latency: this many pings before the transfers. */
const IDLE_PINGS = 5;

/** Overall progress (0–100) at the start of each phase; a phase fills up to the next one. */
const PHASES = [['starting', 0], ['latency', 2], ['download', 15], ['upload', 57], ['done', 100]];

/** A run that has not written its process id after this many seconds never started. */
const START_GRACE = 15;

/** A run older than this is stale whatever its state says (the runner stops itself long before). */
const RUN_MAX = 180;

const STATES = ['idle', 'running', 'done', 'failed', 'cancelled'];
const ERRORS = ['unreachable', 'no-tls', 'no-wan', 'interrupted', 'internal'];

function clamp(v, lo, hi) {
	return v < lo ? lo : v > hi ? hi : v;
}

function num_opt(v, def, lim) {
	const n = (type(v) == 'int' || type(v) == 'double') ? v : (type(v) == 'string' && match(v, /^[0-9]+$/) ? +v : null);

	return n == null ? def : clamp(int(n), lim[0], lim[1]);
}

function valid_url(u) {
	return type(u) == 'string' && length(u) <= 512 && !!match(u, /^https?:\/\/[A-Za-z0-9.:-]+(\/[^ \t'"`\\$;&|<>]*)?$/);
}

function valid_host(h) {
	return type(h) == 'string' && length(h) <= 253 && !!match(h, /^[A-Za-z0-9][A-Za-z0-9.:-]*$/);
}

/** The `orbo.speedtest` section (or null) → settings with defaults; invalid values fall back. */
function settings(s) {
	s = type(s) == 'object' ? s : {};

	const db = s.db;

	return {
		download_url: valid_url(s.download_url) ? s.download_url : DEFAULTS.download_url,
		upload_url: valid_url(s.upload_url) ? s.upload_url : DEFAULTS.upload_url,
		ping_host: valid_host(s.ping_host) ? s.ping_host : DEFAULTS.ping_host,
		duration: num_opt(s.duration, DEFAULTS.duration, LIMITS.duration),
		streams: num_opt(s.streams, DEFAULTS.streams, LIMITS.streams),
		limit_mb: num_opt(s.limit_mb, DEFAULTS.limit_mb, LIMITS.limit_mb),
		persist: s.persist == '1' || s.persist === true,
		db: type(db) == 'string' && match(db, /^\/etc\/orbo\/[A-Za-z0-9_.-]+$/) && index(db, '..') < 0 ? db : DEFAULTS.db,
	};
}

/** Host name of a URL (shown as "server"). */
function url_host(u) {
	const m = match(u ?? '', /^https?:\/\/([^\/:]+)/);

	return m ? m[1] : null;
}

/** Download URL for `bytes`: `{bytes}` in the template is replaced; without it the URL is used as is. */
function download_url(tpl, bytes) {
	return replace(tpl, '{bytes}', `${int(bytes)}`);
}

/* ── interfaces ──────────────────────────────────────────────────────── */

function default_route(i) {
	let best = null;

	for (let r in [...(i?.route ?? [])])
		if (r?.mask == 0 && r?.target == '0.0.0.0')
			best = best == null || (r.metric ?? 0) < best ? (r.metric ?? 0) : best;

	return best;
}

/**
 * Lines the test can run on, from `network.interface dump`: up interfaces with an IPv4 default
 * route, lowest metric first. The first one carries the router's own traffic (`primary`).
 * → [{ iface, device, primary }]
 */
function wan_lines(dump) {
	let out = [];

	for (let i in dump?.interface ?? []) {
		const dev = i?.l3_device ?? i?.device;
		const metric = default_route(i);

		if (!i?.up || metric == null || type(i?.interface) != 'string' || type(dev) != 'string')
			continue;

		if (!match(dev, /^[A-Za-z0-9_.@-]{1,15}$/) || !match(i.interface, /^[A-Za-z0-9_]{1,32}$/))
			continue;

		push(out, { iface: i.interface, device: dev, metric: (i.metric ?? 0) + metric });
	}

	out = sort(out, (a, b) => a.metric - b.metric || (a.iface < b.iface ? -1 : 1));

	return map(out, (l, n) => ({ iface: l.iface, device: l.device, primary: n == 0 }));
}

/**
 * Picks the line to test. `wanted` empty = the primary line.
 * → [line, null] or [null, { iface: 'none' | 'not-found' | 'not-allowed' }]
 * A line other than the primary one needs mwan3 (`mwan3 use <iface>` routes the transfers there).
 */
function pick_line(lines, wanted, has_mwan3) {
	if (!length(lines))
		return [null, { iface: 'none' }];

	if (wanted == null || wanted == '')
		return [lines[0], null];

	for (let l in lines)
		if (l.iface == wanted)
			return l.primary || has_mwan3 ? [l, null] : [null, { iface: 'not-allowed' }];

	return [null, { iface: 'not-found' }];
}

/** Whether sqm-scripts shapes this line (an enabled queue on its interface or device). */
function sqm_on(sections, line) {
	for (let s in sections ?? [])
		if (s?.['.type'] == 'queue' && (s.enabled == '1' || s.enabled === true) && (s.interface == line?.device || s.interface == line?.iface))
			return true;

	return false;
}

/* ── command lines ───────────────────────────────────────────────────── */

/** The test must be sent through mwan3 to leave by this line (`forced`: a scheduled test with several lines up, #397). */
function routed(line) {
	return line?.primary === false || !!line?.forced;
}

/** Prefix that routes a command over a line other than the primary one. */
function wrap(line) {
	return routed(line) ? `/usr/sbin/mwan3 use ${line.iface} ` : '';
}

/**
 * One round: `streams` requests in parallel, each printing `rc=<exit status>`. `post` = the file to
 * upload (POST), else a download to /dev/null. Exits when the last request ends.
 */
function round_cmd(url, streams, line, post, timeout) {
	const f = post ? ` --post-file=${sh_quote(post)}` : '';
	const req = `${wrap(line)}uclient-fetch -q -T ${timeout ?? 15} -O /dev/null${f} ${sh_quote(url)} >/dev/null 2>&1`;
	let ids = [];

	for (let i = 1; i <= streams; i++)
		push(ids, i);

	return `for i in ${join(' ', ids)}; do (${req}; echo "rc=$?") & done; wait`;
}

/** Ping command; `-I <device>` for a line other than the primary one. */
function ping_cmd(host, count, line, deadline) {
	const dev = routed(line) ? `-I ${line.device} ` : '';
	const w = deadline ? ` -w ${deadline}` : '';

	return `ping ${dev}-c ${count} -W 2${w} ${sh_quote(host)}`;
}

/** Successful requests in a round's output. */
function round_ok(out) {
	let n = 0;

	for (let l in split(out ?? '', '\n'))
		if (trim(l) == 'rc=0')
			n++;

	return n;
}

/* ── measurements ────────────────────────────────────────────────────── */

/** Round-trip times (ms) from ping output, in order. */
function parse_ping(out) {
	const rtt = [];

	for (let l in split(out ?? '', '\n')) {
		const m = match(l, /time=([0-9]+(\.[0-9]+)?) ?ms/);

		if (m)
			push(rtt, +m[1]);
	}

	return rtt;
}

function median(list) {
	const s = sort([...list], (a, b) => a - b);
	const n = length(s);

	if (!n)
		return null;

	return n % 2 ? s[n >> 1] : (s[n / 2 - 1] + s[n / 2]) / 2.0;
}

function round1(v) {
	if (v == null)
		return null;

	const x = int(v * 10 + 0.5);

	// Whole numbers stay integers (JSON `8`, not `8.0`).
	return x % 10 ? x / 10.0 : x / 10;
}

/** { ms (median), jitter (mean change between pings) } or null without samples. */
function latency(rtt) {
	if (!length(rtt))
		return null;

	let j = 0;

	for (let i = 1; i < length(rtt); i++)
		j += rtt[i] > rtt[i - 1] ? rtt[i] - rtt[i - 1] : rtt[i - 1] - rtt[i];

	return { ms: round1(median(rtt)), jitter: round1(length(rtt) > 1 ? j / (length(rtt) - 1.0) : 0) };
}

/** Pings taken while a transfer ran: the first one went out before the line filled up. */
function loaded_latency(rtt) {
	return latency(length(rtt) > 1 ? slice(rtt, 1) : rtt);
}

/**
 * Throughput in bit/s from the rounds [{ bytes, secs }]. The first round (slow start, a request
 * size far too small) is left out when the others cover at least a second.
 */
function throughput(rounds) {
	let b = 0, s = 0, b1 = 0, s1 = 0;

	for (let i, r in rounds ?? []) {
		b += r.bytes;
		s += r.secs;

		if (i > 0) {
			b1 += r.bytes;
			s1 += r.secs;
		}
	}

	if (s1 >= 1)
		return int(b1 * 8.0 / s1);

	return s > 0 ? int(b * 8.0 / s) : 0;
}

/**
 * Request size of the next round: aims at ROUND_TARGET seconds per round, grows at most 8× and
 * shrinks at most 4× per round, does not run far past the end of the phase (`remaining` s) or the
 * data budget (`budget` bytes for all streams).
 */
function next_chunk(prev, secs, remaining, budget, streams, lim) {
	let c = secs > 0.05 ? prev * ROUND_TARGET / secs : prev * 8;

	c = clamp(c, prev / 4.0, prev * 8);

	if (secs > 0.05)
		c = min(c, prev * (remaining > 0.5 ? remaining : 0.5) / secs);

	c = min(c, budget / ((streams || 1) * 1.0));

	return int(clamp(c, lim.lo, lim.hi));
}

/**
 * Largest upload request: uclient-fetch reads the whole file into memory before sending it, so all
 * streams together (plus the file in /tmp) stay under an eighth of the available memory.
 */
function upload_cap(meminfo, streams) {
	const m = match(meminfo ?? '', /MemAvailable:[ \t]*([0-9]+) kB/);
	const avail = m ? +m[1] * 1024 : 64 * 1048576;
	const cap = int(avail / 8.0 / ((streams || 1) + 1));

	return clamp(cap - cap % 65536, CHUNK.up.lo, CHUNK.up.hi);
}

/** /proc/stat → { cpu0: [busy, total] } ticks per core (#397). */
function parse_cpu(text) {
	const out = {};

	for (let l in split(text ?? '', '\n')) {
		const m = match(l, /^(cpu[0-9]+) +(.*)$/);

		if (!m)
			continue;

		// user nice system idle iowait irq softirq steal (guest time is in user already)
		const f = map(slice(split(trim(m[2]), / +/), 0, 8), (v) => +v);
		let total = 0;

		for (let v in f)
			total += v;

		out[m[1]] = [total - (f[3] ?? 0) - (f[4] ?? 0), total];
	}

	return out;
}

/**
 * What a scheduled test saw on the router in one direction (#397): { cpu (percent, the busiest core),
 * other_bps (traffic on the line that was not the test; a tenth is left for headers), capped (the
 * largest request the router can make took under a second, or the data limit came early: the test cannot
 * show the line's speed) }.
 */
function probe(cpu0, cpu1, dev0, dev1, bytes, secs, capped) {
	const out = {};
	let cpu = null;

	for (let c, a in cpu0 ?? {}) {
		const b = cpu1?.[c];

		if (b && b[1] > a[1])
			cpu = max(cpu ?? 0, int((b[0] - a[0]) * 100 / (b[1] - a[1])));
	}

	if (cpu != null)
		out.cpu = cpu;

	if (dev0 != null && dev1 != null && dev1 >= dev0 && secs > 0)
		out.other_bps = int(max(0, dev1 - dev0 - bytes * 1.1) * 8 / secs);

	if (capped)
		out.capped = true;

	return out;
}

/** Bufferbloat grade from the extra latency under load (ms); null without a measurement. */
function grade(bloat) {
	if (bloat == null)
		return null;

	for (let g in GRADES)
		if (bloat < g[0])
			return g[1];

	return 'F';
}

/**
 * The result of a run.
 * m = { ts, line, server, sqm, duration, down: { bps, bytes }, up: { bps, bytes },
 *       idle: rtt[], loaded_down: rtt[], loaded_up: rtt[] }
 */
function make_result(m) {
	const idle = latency(m.idle ?? []);
	const ld = loaded_latency(m.loaded_down ?? []);
	const lu = loaded_latency(m.loaded_up ?? []);
	const r = {
		ts: m.ts,
		iface: m.line?.iface,
		device: m.line?.device,
		server: m.server,
		sqm: !!m.sqm,
		duration: m.duration,
		down_bps: m.down?.bps ?? 0,
		up_bps: m.up?.bps ?? 0,
		bytes: (m.down?.bytes ?? 0) + (m.up?.bytes ?? 0),
	};

	if (m.scheduled)
		r.scheduled = true;

	if (idle) {
		r.idle_ms = idle.ms;
		r.jitter_ms = idle.jitter;
	}

	if (ld)
		r.loaded_down_ms = ld.ms;

	if (lu)
		r.loaded_up_ms = lu.ms;

	const loaded = ld && lu ? max(ld.ms, lu.ms) : (ld ?? lu)?.ms;

	if (loaded != null)
		r.loaded_ms = loaded;

	if (idle && loaded != null) {
		r.bloat_ms = round1(max(0, loaded - idle.ms));
		r.grade = grade(r.bloat_ms);
	}

	return r;
}

/* ── history ─────────────────────────────────────────────────────────── */

function valid_result(r) {
	return type(r) == 'object' && type(r.ts) == 'int' && type(r.iface) == 'string' &&
		type(r.down_bps) == 'int' && type(r.up_bps) == 'int';
}

/** A stored history (RAM or flash file) → valid results, newest first, at most MAX_HISTORY. */
function check_history(raw) {
	const list = type(raw) == 'object' && raw.v == 1 ? raw.results : raw;
	const out = filter(type(list) == 'array' ? list : [], valid_result);

	return slice(sort(out, (a, b) => b.ts - a.ts), 0, MAX_HISTORY);
}

function history_add(list, r) {
	return check_history([r, ...(list ?? [])]);
}

/** What goes to flash: `{ v: 1, results }`. */
function snapshot(list) {
	return { v: 1, results: check_history(list) };
}

/* ── status ──────────────────────────────────────────────────────────── */

/** Overall progress (0–100) for `frac` (0–1) of `phase`. */
function progress(phase, frac) {
	for (let i, p in PHASES)
		if (p[0] == phase) {
			const next = PHASES[i + 1]?.[1] ?? 100;

			return int(p[1] + (next - p[1]) * clamp(frac ?? 0, 0, 1));
		}

	return 0;
}

/** Bytes a run is expected to use: the last result on this line, else the configured limit. */
function estimate(cfg, last) {
	const cap = cfg.limit_mb * 1000000;

	if (last?.down_bps > 0 && last?.up_bps > 0) {
		const d = min(cap, last.down_bps / 8.0 * cfg.duration);
		const u = min(cap, last.up_bps / 8.0 * cfg.duration);

		return { bytes: int((d + u) * 1.05), basis: 'last' };
	}

	return { bytes: 2 * cap, basis: 'limit' };
}

/**
 * Is the run described by `st` (state.json) still going? `lock` = the lock directory's mtime or
 * null, `alive(pid)` whether that process is an orbo-speedtest runner.
 */
function running(st, lock, alive, now) {
	if (lock == null)
		return false;

	if (now - lock > RUN_MAX)
		return false;

	if (type(st?.pid) == 'int')
		return !!alive(st.pid);

	return now - lock <= START_GRACE;
}

/**
 * Takes the lock of the one test at a time (#397: rpcd and cron both start tests, so taking over the
 * lock of a dead run is done under a flock) and writes the first state. `is_running()`: the run
 * holding the lock is alive. Released by the runner, with release(). → true when taken.
 */
function claim(fs, dir, is_running, state) {
	fs.mkdir('/tmp/orbo', 0700);
	fs.mkdir(dir, 0700);

	const guard = fs.open(`${dir}/claim`, 'a', 0600);

	if (type(guard?.lock) == 'function')
		guard.lock('x');

	let got = fs.mkdir(`${dir}/lock`, 0700);

	// The previous run died without cleaning up: take over its lock.
	if (!got && !is_running()) {
		fs.rmdir(`${dir}/lock`);
		got = fs.mkdir(`${dir}/lock`, 0700);
	}

	if (got) {
		fs.unlink(`${dir}/cancel`);
		files(fs).save(`${dir}/state.json`, state);
	}

	guard?.close();

	return !!got;
}

/**
 * The end of a run: writes its last state and gives the lock back, under the same flock, so claim() never finds
 * an ended run that still holds the lock (it would refuse a new test, or have its own lock removed). The last
 * thing a run does: whoever reads the last state can start the next test.
 */
function release(fs, dir, state) {
	const guard = fs.open(`${dir}/claim`, 'a', 0600);

	if (type(guard?.lock) == 'function')
		guard.lock('x');

	files(fs).save(`${dir}/state.json`, state);
	fs.rmdir(`${dir}/lock`);
	guard?.close();
}

/** The `status` reply. st = state.json, run = running(), last = newest result. */
function view(st, run, last, cfg) {
	const out = {
		state: 'idle',
		progress: 0,
		server: url_host(cfg.download_url),
		estimate: estimate(cfg, last),
	};

	if (type(st) == 'object' && st.state in STATES) {
		out.state = st.state;

		for (let k in ['phase', 'started', 'finished', 'iface', 'scheduled'])
			if (st[k] != null)
				out[k] = st[k];

		if (type(st.live) == 'object')
			out.live = st.live;

		if (st.error in ERRORS)
			out.error = st.error;

		out.progress = st.state == 'done' ? 100 : int(clamp(st.progress ?? 0, 0, 100));
	}

	// A run that died (power cut, OOM kill, rpcd restart) must not look like it is still going.
	if (out.state == 'running' && !run) {
		out.state = 'failed';
		out.error = 'interrupted';
		delete out.live;
	}

	if (out.state != 'running')
		delete out.phase;

	if (last)
		out.last = last;

	return out;
}

/** The event `orbo-event record` stores when a run ends. */
function event_of(st, r) {
	if (st == 'done' && r)
		return {
			type: 'system', severity: 'info', key: 'events.speedtest.done', iface: r.iface,
			params: {
				iface: r.iface,
				down: round1(r.down_bps / 1000000.0),
				up: round1(r.up_bps / 1000000.0),
				grade: r.grade ?? '-',
			},
		};

	return null;
}

function event_failed(iface, error) {
	return {
		type: 'system', severity: 'warning', key: 'events.speedtest.failed', iface,
		params: { iface: iface ?? '-', reason: error ?? 'internal' },
	};
}

export {
	DIR, DEFAULTS, LIMITS, MAX_HISTORY, CHUNK, IDLE_PINGS, START_GRACE, RUN_MAX, STATES, ERRORS,
	settings, url_host, download_url, wan_lines, pick_line, sqm_on,
	wrap, round_cmd, ping_cmd, round_ok,
	parse_ping, median, latency, loaded_latency, throughput, next_chunk, upload_cap, parse_cpu, probe, grade, make_result,
	check_history, history_add, snapshot,
	progress, estimate, running, claim, release, view, event_of, event_failed
};
