// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of connection quality over time (#254): latency, jitter and loss of each uplink, once a
// minute, kept in RAM for 24 hours. The cron runner (router/libexec/orbo-quality) pings and stores;
// `orbo.wan quality` (router/ucode/orbo-wan.uc) reads. No I/O and no native modules
// (router/tests/unit runs it with a plain ucode).
// Installed as /usr/share/ucode/orbo/quality.uc, imported as 'orbo.quality'.

'use strict';

import * as E from 'orbo.events';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function`.

/** Ping targets when neither orbo.quality nor the uplink's mwan3 health checks name any. */
const DEFAULT_TARGETS = ['1.1.1.1', '9.9.9.9'];
const MAX_TARGETS = 3;

/** One sample a minute, 24 hours of them. */
const STEP = 60;
const KEEP = 86400;
const MAX_SAMPLES = 1440;

/** Pings per target and run (orbo.quality.count), one second apart. */
const DEFAULT_COUNT = 5;
const MAX_COUNT = 10;

const UPLINKS = ['wan', 'wan2', 'wwan'];
const STATES = ['up', 'standby', 'down'];

const IPV4 = /^(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}$/;
const DEVICE = /^[A-Za-z0-9][A-Za-z0-9._@-]{0,14}$/;

/* ── settings ────────────────────────────────────────────────────────── */

function is_ipv4(s) {
	return type(s) == 'string' && match(s, IPV4) != null;
}

function list_of(v) {
	return type(v) == 'array' ? v : (v == null ? [] : [v]);
}

/** Valid IPv4 targets of a UCI list, without duplicates, at most MAX_TARGETS. */
function targets_list(v) {
	const out = [];

	for (let x in list_of(v)) {
		x = trim(`${x}`);

		if (is_ipv4(x) && !(x in out) && length(out) < MAX_TARGETS)
			push(out, x);
	}

	return out;
}

/**
 * `orbo.quality` (a missing section means the defaults): `enabled` (1), `count` pings per target and
 * run (5, 1-10), `gateway` (1: also ping the uplink's gateway), `target` (list; empty: each uplink's
 * mwan3 `track_ip`, else DEFAULT_TARGETS).
 */
function settings(s) {
	let count = +(s?.count ?? DEFAULT_COUNT);

	if (type(count) != 'int' || count < 1)
		count = DEFAULT_COUNT;

	return {
		enabled: s?.enabled != '0',
		count: min(count, MAX_COUNT),
		gateway: s?.gateway != '0',
		targets: targets_list(s?.target),
	};
}

/** Targets of uplink `id`: the configured ones, else its mwan3 health checks, else the defaults. */
function targets_of(cfg, id, mwan3) {
	if (length(cfg?.targets))
		return cfg.targets;

	const s = mwan3?.[id];
	const track = s?.['.type'] == 'interface' ? targets_list(s.track_ip) : [];

	return length(track) ? track : DEFAULT_TARGETS;
}

/* ── what to measure ─────────────────────────────────────────────────── */

/** Role of an uplink this minute: carrying traffic (`up`), mwan3's backup (`standby`) or `down`. */
function state_of(u) {
	if (!u?.up || u.mwan3 == 'offline' || u.mwan3 == 'disabled')
		return 'down';

	return u.mwan3 == 'standby' ? 'standby' : 'up';
}

/**
 * Uplinks to measure this minute, from the `WanOverview` (`orbo.wan` `live_overview`), the layer-3
 * device of each uplink (`devs`: id → netifd `l3_device`, PPPoE's `pppoe-wan` included), the
 * settings and the mwan3 config. One Internet unless dual WAN (#217): outside dual WAN only the
 * uplink in use is measured; with dual WAN every member, the backup included.
 *
 * → [{ id, state, dev?, gateway?, targets, wrap }]. `dev` is absent when there is nothing to ping
 * (down, or no device): the sample is then `down` without pings. `wrap`: route the pings with
 * `mwan3 use <id>` (dual WAN), so the backup is measured over its own line.
 */
function plan(ov, devs, cfg, mwan3) {
	const dual = E.is_dual(ov);
	const out = [];

	for (let u in E.shown_uplinks(ov)) {
		if (!(u?.interface in UPLINKS))
			continue;

		const id = u.interface;
		const dev = devs?.[id];
		const job = { id, state: state_of(u), targets: targets_of(cfg, id, mwan3), wrap: dual && u.mwan3 != null };

		// mwan3 offline with netifd up: the line is there but answers badly; measure it anyway.
		if (u.up && type(dev) == 'string' && match(dev, DEVICE) != null)
			job.dev = dev;

		const gw = u.ipv4?.gateway;

		if (cfg?.gateway && is_ipv4(gw) && !(gw in job.targets))
			job.gateway = gw;

		push(out, job);
	}

	return out;
}

/** Shell command pinging `target` from a job (busybox ping: one second apart, 2 s per reply). */
function ping_cmd(job, target, count) {
	if (!is_ipv4(target) || job?.dev == null || match(job.dev, DEVICE) == null)
		return null;

	const wrap = job.wrap && job.id in UPLINKS ? `/usr/sbin/mwan3 use ${job.id} ` : '';

	return `${wrap}ping -c ${count} -W 2 -w ${count + 3} -I ${job.dev} ${target}`;
}

/* ── one minute ──────────────────────────────────────────────────────── */

/**
 * busybox (or iputils) ping output → { sent, rtt: [ms…] }. `sent` falls back to `count` when ping
 * printed no statistics (no route, the device went away): every probe is then lost.
 */
function parse_ping(out, count) {
	const rtt = [];
	let sent = null;

	for (let l in split(out ?? '', '\n')) {
		let m = match(l, /time=([0-9]+(\.[0-9]+)?) ?ms/);

		if (m) {
			push(rtt, +m[1]);
			continue;
		}

		m = match(l, /^([0-9]+) packets transmitted/);

		if (m)
			sent = +m[1];
	}

	if (sent == null || sent < length(rtt))
		sent = max(count ?? 0, length(rtt));

	return { sent, rtt };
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

/** Mean change between consecutive replies of each target, averaged over the targets; null below 2. */
function jitter(results) {
	let sum = 0, n = 0;

	for (let r in results) {
		const x = r?.rtt ?? [];

		for (let i = 1; i < length(x); i++) {
			const d = x[i] - x[i - 1];

			sum += d < 0 ? -d : d;
			n++;
		}
	}

	return n ? sum / n : null;
}

function loss_of(results) {
	let sent = 0, got = 0;

	for (let r in results) {
		sent += r?.sent ?? 0;
		got += length(r?.rtt ?? []);
	}

	return sent ? round1(((sent - got) * 100.0) / sent) : null;
}

/**
 * The sample of one job: `results` = parse_ping() of each target, `gw` = parse_ping() of the
 * gateway (or null). → { t, state, ms?, jitter?, loss?, gw?, gw_loss? }, `t` the start of the minute.
 * A down uplink (nothing pinged) has `state` only.
 */
function sample(job, results, gw, now) {
	const s = { t: now - now % STEP, state: job?.state in STATES ? job.state : 'down' };

	if (!length(results))
		return s;

	let all = [];

	for (let r in results)
		all = [...all, ...(r?.rtt ?? [])];

	const loss = loss_of(results);

	if (loss != null)
		s.loss = loss;

	if (length(all)) {
		s.ms = round1(median(all));

		const j = jitter(results);

		if (j != null)
			s.jitter = round1(j);
	}

	if (gw) {
		if (length(gw.rtt))
			s.gw = round1(median(gw.rtt));

		const gl = loss_of([gw]);

		if (gl != null)
			s.gw_loss = gl;
	}

	return s;
}

/* ── the 24-hour ring in RAM ─────────────────────────────────────────── */

function valid_sample(s) {
	if (type(s) != 'object' || type(s.t) != 'int' || !(s.state in STATES))
		return false;

	for (let k in ['ms', 'jitter', 'loss', 'gw', 'gw_loss'])
		if (s[k] != null && !(type(s[k]) in ['int', 'double']))
			return false;

	return true;
}

/** A ring read back from RAM: `{ v: 1, uplinks: { <id>: { targets, gateway?, samples } } }`. */
function ring_check(r) {
	const out = { v: 1, uplinks: {} };

	if (type(r) != 'object' || r.v != 1 || type(r.uplinks) != 'object')
		return out;

	for (let id, u in r.uplinks) {
		if (!(id in UPLINKS) || type(u) != 'object')
			continue;

		const e = { targets: targets_list(u.targets), samples: filter(list_of(u.samples), valid_sample) };

		if (is_ipv4(u.gateway))
			e.gateway = u.gateway;

		out.uplinks[id] = e;
	}

	return out;
}

/** Drops samples older than 24 h (or from the future: the clock moved back) and empty uplinks. */
function ring_prune(r, now) {
	for (let id in keys(r.uplinks)) {
		const u = r.uplinks[id];

		u.samples = filter(u.samples, (s) => s.t > now - KEEP && s.t <= now);

		if (length(u.samples) > MAX_SAMPLES)
			u.samples = slice(u.samples, -MAX_SAMPLES);

		if (!length(u.samples))
			delete r.uplinks[id];
	}

	return r;
}

/** Adds the sample of `job`; a second run in the same minute replaces that minute's sample. */
function ring_add(r, job, s, now) {
	const u = r.uplinks[job.id] ??= { targets: [], samples: [] };

	u.targets = [...job.targets];

	if (job.gateway)
		u.gateway = job.gateway;
	else
		delete u.gateway;

	const last = u.samples[length(u.samples) - 1];

	if (last?.t == s.t)
		u.samples[length(u.samples) - 1] = s;
	else
		push(u.samples, s);

	return ring_prune(r, now);
}

/* ── `orbo.wan quality` ──────────────────────────────────────────────── */

/**
 * `ConnectionQuality` (ui/src/api/types.ts): the settings, the time of the newest sample and each
 * uplink's samples, oldest first. Every uplink that has samples is listed; the UI applies the
 * single-Internet rule (one series outside dual WAN).
 */
function view(cfg, r, now) {
	const ring = ring_prune(ring_check(r), now);
	const out = { enabled: cfg.enabled, interval: STEP, count: cfg.count, uplinks: [] };
	let last = null;

	for (let id in UPLINKS) {
		const u = ring.uplinks[id];

		if (!u)
			continue;

		const e = { interface: id, targets: u.targets, samples: u.samples };

		if (u.gateway)
			e.gateway = u.gateway;

		push(out.uplinks, e);

		const t = u.samples[length(u.samples) - 1].t;

		if (last == null || t > last)
			last = t;
	}

	if (last != null)
		out.updated = last;

	return out;
}

export {
	DEFAULT_TARGETS,
	MAX_TARGETS,
	STEP,
	KEEP,
	MAX_SAMPLES,
	DEFAULT_COUNT,
	MAX_COUNT,
	is_ipv4,
	targets_list,
	settings,
	targets_of,
	state_of,
	plan,
	ping_cmd,
	parse_ping,
	median,
	round1,
	jitter,
	sample,
	ring_check,
	ring_prune,
	ring_add,
	view
};
