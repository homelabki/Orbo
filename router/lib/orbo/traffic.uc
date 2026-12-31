// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Traffic counters (#41): pure logic shared by the cron sampler (router/libexec/orbo-traffic) and
// the rpcd plugin (router/ucode/orbo-traffic.uc). No I/O here, so router/tests/unit can drive it.
//
// Model
// - The sampler runs once a minute from cron. It reads cumulative byte counters (sysfs per network
//   device, nftables or nlbwmon per client), turns them into deltas and spreads each delta over the
//   time it covers.
// - Deltas land in accumulators (`acc`), one per resolution, keyed by bucket start time. A bucket is
//   moved into its ring buffer once it is closed, so the big rings are only rewritten when a bucket
//   closes: m1 every minute, m5 every 5 minutes, h1 every hour.
// - Rings are fixed-size circular buffers: slot = (bucket / step) % len. `head` is the newest bucket
//   written; advancing it zeroes the skipped slots.
// - Values are bytes, already from the user's point of view: `d` is download (towards the home), `u`
//   upload. Keys: `t` (total over WAN interfaces), `i:<interface>`, `c:<client id>`.

'use strict';

const RINGS = {
	m1: { step: 60, len: 1440 },	// 24 h, interfaces and total
	m5: { step: 300, len: 288 },	// 24 h, clients and total
	h1: { step: 3600, len: 720 },	// 30 days, everything
};

/** Which keys each ring stores: `i` interfaces, `c` clients, `t` total. */
const RING_KEYS = { m1: 'it', m5: 'ct', h1: 'ict' };

/** A sample more than this far from the previous one only re-bases the counters (seconds). */
const MAX_GAP = 600;

/**
 * Fastest an interface counter may grow, bytes/s (10 Gbit/s): a bigger delta is a counter glitch
 * (a driver reading backwards then forwards, a device swapped under the same name), not traffic, and
 * would draw a spike of many Gbit/s (#214). Such a sample only re-bases. With the link speed known
 * (`speed`, Mbit/s from sysfs), the cap is that speed (+10 %), each way.
 */
const MAX_RATE = 1250000000;
/** Client series kept at most (raw counters and series). The rest is ignored until some expire. */
const MAX_CLIENTS = 256;
const MAX_RAW = 1024;
/** A client's `rate` comes from the last sample while it is at most this old (seconds; cron runs every minute). */
const RATE_FRESH = 150;

const DEFAULTS = { persist: false, save_interval: 3600, db: '/etc/orbo/traffic.json' };
const MIN_SAVE = 3600, MAX_SAVE = 86400;

const RANGES = { '1h': 3600, '24h': 86400, '30d': 2592000 };
const STEPS = {
	'1h': { it: [60, 300], c: [300] },
	'24h': { it: [60, 300, 3600], c: [300, 3600] },
	'30d': { it: [3600, 86400], c: [3600, 86400] },
};
const DEFAULT_STEP = { '1h': 60, '24h': 3600, '30d': 86400 };

/* ── numbers ─────────────────────────────────────────────────────────── */

function num(v) {
	if (v == null || v === '' || type(v) == 'bool')
		return null;

	v = +v;

	return (type(v) == 'int' || type(v) == 'double') && v == v && v >= 0 ? int(v) : null;
}

function floor_to(t, step) {
	return t - t % step;
}

/** Splits integer `v` in proportion to `weights` (non-negative ints); the remainder goes to the last part. */
function divide(v, weights) {
	let total = 0, given = 0;
	const out = [];

	for (let w in weights)
		total += w;

	for (let i = 0; i < length(weights); i++) {
		const share = i == length(weights) - 1 ? v - given : (total ? int(v * weights[i] / total) : 0);

		push(out, share);
		given += share;
	}

	return out;
}

/** Buckets of `step` seconds overlapping [t0, t1), with the overlap in seconds: [[bucket, seconds], …]. */
function spread(t0, t1, step) {
	const out = [];

	for (let b = floor_to(t0, step); b < t1; b += step) {
		const lo = b > t0 ? b : t0, hi = b + step < t1 ? b + step : t1;

		if (hi > lo)
			push(out, [b, hi - lo]);
	}

	return out;
}

/* ── ring buffers ────────────────────────────────────────────────────── */

function ring_new(name) {
	const r = RINGS[name];

	return { step: r.step, len: r.len, head: null, s: {} };
}

/** A ring read from disk, or a new one if it does not have the expected shape. */
function ring_check(name, r) {
	const want = RINGS[name];

	if (type(r) != 'object' || r.step != want.step || r.len != want.len || type(r.s) != 'object')
		return ring_new(name);

	for (let k, s in r.s) {
		if (type(s?.d) != 'array' || type(s?.u) != 'array' || length(s.d) != r.len || length(s.u) != r.len) {
			delete r.s[k];
			continue;
		}

		// `sum` is the series total, kept up to date by ring_put/ring_advance; rebuilt if missing.
		if (type(s.sum) != 'array' || length(s.sum) != 2) {
			let d = 0, u = 0;

			for (let i = 0; i < r.len; i++) {
				d += s.d[i];
				u += s.u[i];
			}

			s.sum = [d, u];
		}
	}

	return r;
}

function zeros(n) {
	const a = [];

	for (let i = 0; i < n; i++)
		push(a, 0);

	return a;
}

function slot(r, b) {
	return int(b / r.step) % r.len;
}

function ring_advance(r, b) {
	if (r.head == null) {
		r.head = b;
		return;
	}

	if (b <= r.head)
		return;

	const n = int((b - r.head) / r.step);

	for (let k, s in r.s) {
		if (n >= r.len) {
			s.d = zeros(r.len);
			s.u = zeros(r.len);
			s.sum = [0, 0];
			continue;
		}

		for (let i = 1; i <= n; i++) {
			const j = slot(r, r.head + i * r.step);

			s.sum[0] -= s.d[j];
			s.sum[1] -= s.u[j];
			s.d[j] = 0;
			s.u[j] = 0;
		}
	}

	r.head = b;
}

/** Adds `d`/`u` bytes to bucket `b` of series `key`. Buckets older than the ring are dropped. */
function ring_put(r, b, key, d, u) {
	ring_advance(r, b);

	if (b <= r.head - r.len * r.step)
		return false;

	r.s[key] ??= { d: zeros(r.len), u: zeros(r.len), sum: [0, 0] };

	const s = r.s[key], j = slot(r, b);

	s.d[j] += d;
	s.u[j] += u;
	s.sum[0] += d;
	s.sum[1] += u;

	return true;
}

/** Value of bucket `b` for `key`: [d, u], zero outside the ring. */
function ring_at(r, b, key) {
	const s = r?.s?.[key];

	if (!s || r.head == null || b > r.head || b <= r.head - r.len * r.step)
		return [0, 0];

	const j = slot(r, b);

	return [s.d[j], s.u[j]];
}

/** Drops series that are all zero. */
function ring_prune(r) {
	for (let k, s in r.s)
		if (!s.sum[0] && !s.sum[1])
			delete r.s[k];
}

/* ── accumulators ────────────────────────────────────────────────────── */

function acc_add(acc, step, t0, t1, key, d, u) {
	const parts = spread(t0, t1, step);
	const ws = map(parts, (p) => p[1]);
	const ds = divide(d, ws), us = divide(u, ws);

	for (let i = 0; i < length(parts); i++) {
		if (!ds[i] && !us[i])
			continue;

		const b = `${parts[i][0]}`;

		acc[b] ??= {};
		acc[b][key] ??= [0, 0];
		acc[b][key][0] += ds[i];
		acc[b][key][1] += us[i];
	}
}

/** Buckets in `acc` that are closed at `now` (oldest first). */
function acc_closed(acc, step, now) {
	const cur = floor_to(now, step);

	return sort(filter(map(keys(acc ?? {}), (b) => +b), (b) => b < cur), (a, b) => a - b);
}

/** Moves the closed buckets of `acc` into ring `r`. Returns how many buckets moved. */
function acc_flush(acc, r, now) {
	const closed = acc_closed(acc, r.step, now);

	for (let b in closed) {
		for (let k, v in acc[`${b}`])
			ring_put(r, b, k, v[0], v[1]);

		delete acc[`${b}`];
	}

	// Keep the head current so readers know the ring is up to date even when it was quiet.
	if (length(closed) || r.head != null)
		ring_advance(r, floor_to(now, r.step) - r.step);

	return length(closed);
}

/** [d, u] of bucket `b` for `key`: ring plus the accumulator (buckets not flushed yet). */
function value_at(r, acc, b, key) {
	const v = ring_at(r, b, key);
	const a = acc?.[`${b}`]?.[key];

	return a ? [v[0] + a[0], v[1] + a[1]] : v;
}

/* ── settings ────────────────────────────────────────────────────────── */

/** Effective settings from the `orbo.traffic` UCI section (null when missing). */
function settings(sec) {
	const out = { ...DEFAULTS };

	if (type(sec) != 'object')
		return out;

	out.persist = sec.persist == '1' || sec.persist == 'true' || sec.persist == 'on' || sec.persist === true;

	const iv = num(sec.save_interval);

	if (iv != null)
		out.save_interval = iv < MIN_SAVE ? MIN_SAVE : (iv > MAX_SAVE ? MAX_SAVE : iv);

	// The file is written as root: only a plain file name under /etc/orbo is accepted.
	if (type(sec.db) == 'string' && match(sec.db, /^\/etc\/orbo\/[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$/) &&
	    !match(sec.db, /\.\./) && sec.db != '/etc/orbo/orbo.crt' && sec.db != '/etc/orbo/orbo.key')
		out.db = sec.db;

	return out;
}

/** True when the hourly persistence is on and the last save is at least `save_interval` old. */
function save_due(st, cfg, now) {
	return !!cfg.persist && (st?.saved_at == null || now - st.saved_at >= cfg.save_interval || now < st.saved_at);
}

/** The h1 ring with every pending h1 bucket folded in, as written to flash. */
function snapshot(st, h1, now) {
	const r = json(sprintf('%J', h1));

	for (let b, kv in st?.acc?.h1 ?? {})
		for (let k, v in kv)
			ring_put(r, +b, k, v[0], v[1]);

	const out = { v: 1, saved_at: now, h1: r, meta: st?.meta ?? {} };

	if (st?.since != null)
		out.since = st.since;

	return out;
}

/* ── parsers for the counter sources ─────────────────────────────────── */

function upper_mac(m) {
	return type(m) == 'string' && match(m, /^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/) ? uc(m) : null;
}

function split_lines(text) {
	return type(text) == 'string' ? split(text, '\n') : [];
}

/** /proc/net/arp → { ip: MAC } (complete entries only). */
function parse_arp(text) {
	const out = {};

	for (let line in split_lines(text)) {
		const f = filter(split(trim(line), /\s+/), length);

		if (length(f) < 4 || f[0] == 'IP' || f[2] == '0x0')
			continue;

		const mac = upper_mac(f[3]);

		if (mac && mac != '00:00:00:00:00:00')
			out[f[0]] = mac;
	}

	return out;
}

/** Byte count of one nft set element, in any of the JSON shapes nft uses. */
function elem_bytes(e) {
	const c = e?.elem?.counter ?? e?.counter;

	if (type(c) == 'object')
		return num(c.bytes);

	for (let x in e?.elem?.stmt ?? e?.elem?.expr ?? [])
		if (type(x?.counter) == 'object')
			return num(x.counter.bytes);

	return null;
}

function elem_val(e) {
	const v = type(e) == 'object' ? (e.elem?.val ?? e.val) : e;

	return type(v) == 'string' ? v : null;
}

/**
 * `nft -j list table inet orbo` → { ok, wan: [devices], up: { ip: bytes }, down: { ip: bytes } }.
 * ok is false when the output is not our table (missing table, nft error).
 */
function parse_nft(text) {
	const out = { ok: false, wan: [], up: {}, down: {} };
	let doc;

	try {
		doc = json(text);
	}
	catch (e) {
		return out;
	}

	const sets = {};

	for (let o in doc?.nftables ?? [])
		if (o?.set?.table == 'orbo')
			sets[o.set.name] = o.set;

	if (!sets.wan || !sets.up4 || !sets.down4 || !sets.up6 || !sets.down6)
		return out;

	out.ok = true;

	for (let e in sets.wan.elem ?? [])
		if (elem_val(e) != null)
			push(out.wan, elem_val(e));

	for (let name in ['up4', 'up6', 'down4', 'down6']) {
		const dir = substr(name, 0, length(name) - 1);

		for (let e in sets[name].elem ?? []) {
			const ip = elem_val(e), bytes = elem_bytes(e);

			if (ip != null && bytes != null)
				out[dir][ip] = (out[dir][ip] ?? 0) + bytes;
		}
	}

	return out;
}

/** `nlbw -c json -g mac` → { MAC: { d, u } } (nlbwmon's rx is the client's download), or null. */
function parse_nlbw(text) {
	let doc;

	try {
		doc = json(text);
	}
	catch (e) {
		return null;
	}

	if (type(doc?.columns) != 'array' || type(doc?.data) != 'array')
		return null;

	const col = {};

	for (let i = 0; i < length(doc.columns); i++)
		col[doc.columns[i]] = i;

	if (col.mac == null || col.rx_bytes == null || col.tx_bytes == null)
		return null;

	const out = {};

	for (let row in doc.data) {
		const mac = upper_mac(row?.[col.mac]);

		if (!mac || mac == '00:00:00:00:00:00')
			continue;

		out[mac] ??= { d: 0, u: 0 };
		out[mac].d += num(row[col.rx_bytes]) ?? 0;
		out[mac].u += num(row[col.tx_bytes]) ?? 0;
	}

	return out;
}

/** The nftables table the sampler loads (`nft -f`). Only forwarded traffic through a WAN device counts. */
function nft_ruleset(wan) {
	const elems = length(wan) ? ` elements = { ${join(', ', map(wan, (d) => sprintf('%J', d)))} };` : '';
	const set = (name, t) => `\tset ${name} { type ${t}; size 4096; flags dynamic,timeout; timeout 1d; }\n`;

	return 'table inet orbo\ndelete table inet orbo\n' +
		'table inet orbo {\n' +
		`\tset wan { type ifname;${elems} }\n` +
		set('up4', 'ipv4_addr') + set('down4', 'ipv4_addr') +
		set('up6', 'ipv6_addr') + set('down6', 'ipv6_addr') +
		'\tchain forward {\n' +
		'\t\ttype filter hook forward priority filter + 10; policy accept;\n' +
		'\t\toifname @wan update @up4 { ip saddr counter }\n' +
		'\t\toifname @wan update @up6 { ip6 saddr counter }\n' +
		'\t\tiifname @wan update @down4 { ip daddr counter }\n' +
		'\t\tiifname @wan update @down6 { ip6 daddr counter }\n' +
		'\t}\n' +
		'}\n';
}

/** Commands that replace the WAN device set without touching the counters. */
function nft_wan_update(wan) {
	let s = 'flush set inet orbo wan\n';

	if (length(wan))
		s += `add element inet orbo wan { ${join(', ', map(wan, (d) => sprintf('%J', d)))} }\n`;

	return s;
}

function same_set(a, b) {
	a = sort([...(a ?? [])]);
	b = sort([...(b ?? [])]);

	return join('\n', a) == join('\n', b);
}

/* ── interfaces ──────────────────────────────────────────────────────── */

function default_route(i) {
	for (let r in [...(i?.route ?? [])])
		if (r?.mask == 0 && (r?.target == '0.0.0.0' || r?.target == '::'))
			return true;

	return false;
}

/**
 * What an IPv4 tunnel over an uplink's own IPv6 (Free #425, MAP, DS-Lite) runs on: the netifd entry of `wan6` for
 * `wan`, `wan6_4` or `wan_4`. Null for any other interface.
 */
function carrier_of(dump, i) {
	if (!(i?.proto in ['map', 'ipip6', 'dslite', '464xlat']))
		return null;

	const base = replace(i.interface, /6?_4$/, '');

	return filter(dump.interface, (x) => x?.interface == `${base}6` && x.up && (x.l3_device ?? x.device))[0];
}

/**
 * Interfaces to sample from `network.interface dump`: up, with an L3 device, not loopback, one per
 * device (the first name wins, e.g. `wan` over `wan6`). An IPv4 tunnel counts as the line that carries it, whose
 * bytes are both families: counting the tunnel's too would count IPv4 twice. Role `wan` = has a default route.
 * → { name: { dev, role } }
 */
function pick_interfaces(dump) {
	const out = {}, seen = {};

	for (let i in dump?.interface ?? []) {
		const under = i?.up && type(i?.interface) == 'string' ? carrier_of(dump, i) : null;
		const dev = under ? (under.l3_device ?? under.device) : i?.l3_device ?? i?.device;

		if (!i?.up || type(i?.interface) != 'string' || type(dev) != 'string' || dev == 'lo' || i.interface == 'loopback')
			continue;

		if (!match(dev, /^[A-Za-z0-9_.-]{1,15}$/) || !match(i.interface, /^[A-Za-z0-9_]{1,32}$/))
			continue;

		const role = default_route(i) ? 'wan' : 'lan';

		if (seen[dev] != null) {
			// Same device under a second name (wan/wan6): keep one, but remember it is a WAN.
			if (role == 'wan')
				out[seen[dev]].role = 'wan';

			continue;
		}

		seen[dev] = i.interface;
		out[i.interface] = { dev, role };
	}

	return out;
}

function wan_devices(ifaces) {
	const out = [];

	for (let name, i in ifaces)
		if (i.role == 'wan' && index(out, i.dev) < 0)
			push(out, i.dev);

	return sort(out);
}

/* ── sampling ────────────────────────────────────────────────────────── */

function empty_state() {
	return { v: 1, t: null, ifaces: {}, raw: {}, ids: {}, meta: {}, src: 'none', acc: { m1: {}, m5: {}, h1: {} } };
}

function check_state(st) {
	if (type(st) != 'object' || st.v != 1)
		return empty_state();

	for (let k in ['ifaces', 'raw', 'ids', 'meta'])
		if (type(st[k]) != 'object')
			st[k] = {};

	if (type(st.acc) != 'object')
		st.acc = {};

	if (type(st.last) != 'object' || type(st.last.c) != 'object' || type(st.last.t0) != 'int')
		st.last = null;

	for (let r in keys(RINGS))
		if (type(st.acc[r]) != 'object')
			st.acc[r] = {};

	return st;
}

function delta(prev, cur) {
	if (prev == null || cur == null)
		return null;

	return cur >= prev ? cur - prev : cur;	// smaller: the counter restarted (reboot, table reloaded)
}

/** The ring names a key goes to. */
function rings_for(key) {
	const kind = substr(key, 0, 1);

	return filter(keys(RINGS), (r) => index(RING_KEYS[r], kind) >= 0);
}

/**
 * Folds one observation into the state. obs = {
 *   ifaces: { name: { dev, role, rx, tx } },	// cumulative device counters
 *   raw: { key: { d, u } },			// cumulative per-client counters (key: IP or nlbw:MAC)
 *   ids: { key: client id },			// which client each raw key belongs to (MAC, else the IP)
 *   meta: { id: { mac?, ip?, ip6? } },
 *   src: 'nft' | 'nlbwmon' | 'none',
 * }
 * Returns the state (mutated): new counters, deltas added to the accumulators.
 */
function ingest(st, obs, now) {
	st = check_state(st);

	const rebase = st.t == null || now <= st.t || now - st.t > MAX_GAP;
	// Another client counter source (nlbwmon installed or removed): its counters are unrelated.
	const rebase_c = rebase || (obs.src ?? 'none') != st.src;
	const t0 = st.t;
	const add = (key, d, u) => {
		if (!d && !u)
			return;

		st.since ??= floor_to(t0, 60);

		for (let r in rings_for(key))
			acc_add(st.acc[r], RINGS[r].step, t0, now, key, d, u);
	};

	// Interfaces.
	let td = 0, tu = 0;
	const ifaces = {};

	for (let name, o in obs.ifaces ?? {}) {
		const rx = num(o.rx), tx = num(o.tx);

		if (rx == null || tx == null)
			continue;

		ifaces[name] = { dev: o.dev, role: o.role, rx, tx };

		const p = st.ifaces[name];

		if (rebase || !p || p.dev != o.dev)
			continue;

		const drx = delta(p.rx, rx), dtx = delta(p.tx, tx);
		const speed = num(o.speed);
		const cap = (speed ? min(MAX_RATE, speed * 137500) : MAX_RATE) * (now - t0);

		if (drx > cap || dtx > cap)
			continue;

		const d = o.role == 'wan' ? drx : dtx, u = o.role == 'wan' ? dtx : drx;

		add(`i:${name}`, d, u);

		if (o.role == 'wan') {
			td += d;
			tu += u;
		}
	}

	add('t', td, tu);

	// Clients: deltas per raw counter, summed per client id.
	const raw = {}, per = {}, last = {};
	let n = 0;

	for (let k, o in obs.raw ?? {}) {
		if (n >= MAX_RAW)
			break;

		const d = num(o.d), u = num(o.u);

		if (d == null || u == null)
			continue;

		raw[k] = { d, u };
		n++;

		if (rebase_c)
			continue;

		// A counter we have not seen started at zero since the last sample (new nft element or host).
		const p = st.raw[k] ?? { d: 0, u: 0 };
		const id = obs.ids?.[k] ?? k;

		per[id] ??= [0, 0];
		per[id][0] += delta(p.d, d);
		per[id][1] += delta(p.u, u);
	}

	for (let id, v in per) {
		if (!(id in st.meta) && length(st.meta) >= MAX_CLIENTS)
			continue;

		if (v[0] || v[1]) {
			st.meta[id] = { ...(st.meta[id] ?? {}), ...(obs.meta?.[id] ?? {}), seen: now };
			add(`c:${id}`, v[0], v[1]);
			last[id] = v;
		}
	}

	// Each client's bytes over this sample (#316): its speed now. The 24-hour sums are a sliding
	// window (old traffic drops out as new comes in), not a counter a speed can be derived from.
	st.last = rebase_c ? null : { t0, c: last };

	for (let id, m in obs.meta ?? {})
		if (id in st.meta)
			st.meta[id] = { ...st.meta[id], ...m };

	st.t = now;
	st.ifaces = ifaces;
	st.raw = raw;
	st.src = obs.src ?? 'none';

	return st;
}

/** Forgets client metadata that no ring mentions any more (after a flush and prune). */
function prune_meta(st, rings) {
	for (let id in keys(st.meta)) {
		const key = `c:${id}`;
		let used = false;

		for (let r, ring in rings)
			if (ring && (key in ring.s))
				used = true;

		for (let r, acc in st.acc)
			for (let b, kv in acc)
				if (key in kv)
					used = true;

		if (!used)
			delete st.meta[id];
	}
}

/* ── views ───────────────────────────────────────────────────────────── */

/** Sum of buckets lo..hi (bucket start times, inclusive) for `key`: ring plus accumulator. */
function range_sum(r, acc, key, lo, hi) {
	let d = 0, u = 0;
	const s = r?.s?.[key];

	if (s && r.head != null) {
		const oldest = r.head - (r.len - 1) * r.step;
		const a = lo > oldest ? lo - lo % r.step : oldest, b = hi < r.head ? hi - hi % r.step : r.head;
		const seg = (x, y) => {
			let sd = 0, su = 0;

			if (x > y)
				return [0, 0];

			for (let j = slot(r, x), n = int((y - x) / r.step); n >= 0; n--) {
				sd += s.d[j];
				su += s.u[j];

				if (++j == r.len)
					j = 0;
			}

			return [sd, su];
		};

		if (a <= b && (b - a) / r.step + 1 > r.len / 2 && type(s.sum) == 'array') {
			// Most of the ring: its total minus what lies outside.
			const x = seg(oldest, a - r.step), y = seg(b + r.step, r.head);

			d = s.sum[0] - x[0] - y[0];
			u = s.sum[1] - x[1] - y[1];
		}
		else if (a <= b) {
			const v = seg(a, b);

			d = v[0];
			u = v[1];
		}
	}

	for (let k, kv in acc ?? {}) {
		const v = kv[key];

		if (v && +k >= lo && +k <= hi) {
			d += v[0];
			u += v[1];
		}
	}

	return [d, u];
}

/** Sum of [from, to) for `key` from ring `r` (+ acc); the first bucket counts in proportion. */
function window_sum(r, acc, key, from, to) {
	const first = floor_to(from, r.step);
	let lo = first, d = 0, u = 0;

	// The oldest bucket started before the window: count the part inside it.
	if (first < from) {
		const v = value_at(r, acc, first, key), part = first + r.step - from;

		d += int(v[0] * part / r.step);
		u += int(v[1] * part / r.step);
		lo = first + r.step;
	}

	// Every later bucket whole (the open one holds what happened so far).
	const v = range_sum(r, acc, key, lo, to - 1);

	return { down: d + v[0], up: u + v[1] };
}

/** Seconds east of UTC at `t`, from the router's time zone. */
function tz_offset(t) {
	const lt = localtime(t);

	return lt ? timegm(lt) - t : 0;
}

/** Local day number of `t` (days since 1970-01-01 in the router's time zone). */
function local_day(t, tzoff) {
	return int((t + tzoff(t)) / 86400);
}

/** Buckets of a series: from the bucket holding `end - range` + 1 step to the one holding `end`. */
function bucket_list(end, range, step) {
	const last = floor_to(end, step), n = int(range / step), out = [];

	for (let i = n - 1; i >= 0; i--)
		push(out, last - i * step);

	return out;
}

/** Hourly values grouped into the last `n` local days (oldest first): { start, days: [[d, u]] }. */
function day_series(r, acc, key, now, n, tzoff) {
	const first = local_day(now, tzoff) - n + 1;
	const midnight = (day) => day * 86400 - tzoff(day * 86400);
	const days = [];
	let lo = midnight(first);

	// Hourly buckets go to the local day they start in.
	for (let i = 0; i < n; i++) {
		const hi = midnight(first + i + 1);

		push(days, range_sum(r, acc, key, lo, hi - 1));
		lo = hi;
	}

	return { start: midnight(first), days };
}

function ring_or_new(rings, name) {
	return rings?.[name] ?? ring_new(name);
}

/**
 * Validates `series` arguments. → [query, null] or [null, fields].
 * q = { scope: 'total' | 'interface' | 'client', id?, range?, step? }
 */
function series_query(q) {
	const fields = {};
	const scope = q?.scope ?? 'total';
	const range = q?.range ?? '24h';

	if (!(scope in { total: 1, interface: 1, client: 1 }))
		fields.scope = 'bad-value';

	if (!(range in RANGES))
		fields.range = 'bad-value';

	if (scope != 'total' && (type(q?.id) != 'string' || !length(q.id)))
		fields.id = 'required';
	else if (scope != 'total' && length(q.id) > 64)
		fields.id = 'too-long';

	let step = q?.step;

	if (step == null || step === 0)
		step = (scope == 'client' && range == '1h') ? 300 : DEFAULT_STEP[range];
	else if (length(fields) == 0 && index(STEPS[range][scope == 'client' ? 'c' : 'it'], step) < 0)
		fields.step = 'bad-value';

	if (length(fields))
		return [null, fields];

	return [{ scope, id: scope == 'total' ? null : q.id, range, step }, null];
}

/** The ring a series is read from: the finest one that stores its kind of key, divides the step and spans the range. */
function series_ring(q) {
	const kind = q.scope == 'total' ? 't' : (q.scope == 'interface' ? 'i' : 'c');

	if (q.step != 86400)
		for (let r in ['m1', 'm5', 'h1'])
			if (index(RING_KEYS[r], kind) >= 0 && q.step % RINGS[r].step == 0 &&
			    RINGS[r].step * RINGS[r].len >= RANGES[q.range])
				return r;

	return 'h1';
}

function key_of(q) {
	return q.scope == 'total' ? 't' : (q.scope == 'interface' ? `i:${q.id}` : `c:${q.id}`);
}

/** A time series (validated query, see series_query). → { scope, id?, range, step, start, down: [], up: [] } */
function series(st, rings, q, now, tzoff) {
	st = check_state(st);
	tzoff ??= tz_offset;

	const key = key_of(q);
	const out = { scope: q.scope, range: q.range, step: q.step };

	if (q.id != null)
		out.id = q.id;

	out.down = [];
	out.up = [];

	if (q.step == 86400) {
		const ds = day_series(ring_or_new(rings, 'h1'), st.acc.h1, key, now, 30, tzoff);

		out.start = ds.start;

		for (let v in ds.days) {
			push(out.down, v[0]);
			push(out.up, v[1]);
		}

		return out;
	}

	const name = series_ring(q);
	const r = ring_or_new(rings, name), acc = st.acc[name];
	const buckets = bucket_list(now, RANGES[q.range], q.step);

	out.start = buckets[0];

	for (let b in buckets) {
		const v = range_sum(r, acc, key, b, b + q.step - 1);

		push(out.down, v[0]);
		push(out.up, v[1]);
	}

	return out;
}

function sum_pairs(list) {
	let d = 0, u = 0;

	for (let v in list) {
		d += v[0];
		u += v[1];
	}

	return { down: d, up: u };
}

/** Month totals (30 days) for `key` from h1. */
function month_sum(rings, st, key, now) {
	const r = ring_or_new(rings, 'h1');
	const from = floor_to(now, 3600) - (r.len - 1) * 3600;

	return window_sum(r, st.acc.h1, key, from, now + 1);
}

/** Every series key present anywhere (rings, accumulators, current state). */
function all_keys(st, rings) {
	const seen = {};

	for (let r, ring in rings)
		for (let k in keys(ring?.s ?? {}))
			seen[k] = true;

	for (let r, acc in st.acc)
		for (let b, kv in acc)
			for (let k in keys(kv))
				seen[k] = true;

	for (let name in keys(st.ifaces))
		seen[`i:${name}`] = true;

	return keys(seen);
}

/**
 * The Traffic and Dashboard summary. opts = { limit } (top clients, default 10, 0 = all).
 * → {
 *   now, source, since?, rate: { down, up } (bytes/s, last full minute, WAN),
 *   day: { down, up, busiest_hour?: { start, down, up } },
 *   month: { down, up, days, busiest_day?: { start, down, up } },
 *   interfaces: [{ name, device?, role, day, month }],
 *   clients: [{ id, mac?, ip?, ip6?, day, month, rate? }], clients_total
 *   (rate: bytes/s over the last sample, absent when that sample is older than RATE_FRESH)
 * }
 */
function summary(st, rings, now, opts, tzoff) {
	st = check_state(st);
	tzoff ??= tz_offset;

	const limit = opts?.limit ?? 10;
	const m1 = ring_or_new(rings, 'm1'), m5 = ring_or_new(rings, 'm5'), h1 = ring_or_new(rings, 'h1');
	const day_from = now - 86400;
	const out = { now, source: st.src ?? 'none' };

	if (st.since != null)
		out.since = st.since;

	const last = value_at(m1, st.acc.m1, floor_to(now, 60) - 60, 't');

	out.rate = { down: int(last[0] / 60), up: int(last[1] / 60) };

	out.day = window_sum(m1, st.acc.m1, 't', day_from, now + 1);

	let busiest = null;

	for (let b in bucket_list(now, 86400, 3600)) {
		const v = value_at(h1, st.acc.h1, b, 't');

		if (v[0] + v[1] > 0 && (!busiest || v[0] + v[1] > busiest.down + busiest.up))
			busiest = { start: b, down: v[0], up: v[1] };
	}

	if (busiest)
		out.day.busiest_hour = busiest;

	const ds = day_series(h1, st.acc.h1, 't', now, 30, tzoff);
	let days = 0, bday = null;

	for (let i = 0; i < length(ds.days); i++) {
		const v = ds.days[i];

		if (v[0] + v[1] == 0)
			continue;

		days++;

		// Today is still running: it never counts as the busiest day.
		if (i < length(ds.days) - 1 && (!bday || v[0] + v[1] > bday.down + bday.up))
			bday = { start: ds.start + i * 86400, down: v[0], up: v[1] };
	}

	out.month = { ...sum_pairs(ds.days), days };

	if (bday)
		out.month.busiest_day = bday;

	const ks = all_keys(st, rings);

	out.interfaces = [];

	for (let k in sort(filter(ks, (k) => substr(k, 0, 2) == 'i:'))) {
		const name = substr(k, 2), cur = st.ifaces[name];
		const e = { name, role: cur?.role ?? 'lan' };

		if (cur?.dev)
			e.device = cur.dev;

		e.day = window_sum(m1, st.acc.m1, k, day_from, now + 1);
		e.month = month_sum(rings, st, k, now);

		push(out.interfaces, e);
	}

	const clients = [];
	// Speed now per client (#316): the last sample's bytes, while that sample is recent.
	const fresh = st.last && st.t != null && st.t > st.last.t0 && now >= st.t && now - st.t <= RATE_FRESH;
	const rate_dt = fresh ? st.t - st.last.t0 : 0;

	for (let k in filter(ks, (k) => substr(k, 0, 2) == 'c:')) {
		const id = substr(k, 2), m = st.meta[id] ?? {};
		const e = { id };

		for (let f in ['mac', 'ip', 'ip6'])
			if (m[f] != null)
				e[f] = m[f];

		e.day = window_sum(m5, st.acc.m5, k, day_from, now + 1);
		e.month = month_sum(rings, st, k, now);

		if (rate_dt) {
			const v = st.last.c[id];

			e.rate = { down: v ? int(v[0] / rate_dt) : 0, up: v ? int(v[1] / rate_dt) : 0 };
		}

		push(clients, e);
	}

	sort(clients, (a, b) => {
		const x = b.day.down + b.day.up - a.day.down - a.day.up;

		if (x)
			return x;

		const y = b.month.down + b.month.up - a.month.down - a.month.up;

		return y ? y : (a.id < b.id ? -1 : (a.id > b.id ? 1 : 0));
	});

	out.clients_total = length(clients);
	out.clients = limit > 0 ? slice(clients, 0, limit) : clients;

	return out;
}

export {
	RINGS, RING_KEYS, MAX_GAP, MAX_RATE, MAX_CLIENTS, DEFAULTS,
	divide, spread, ring_new, ring_check, ring_put, ring_at, ring_prune, ring_advance,
	acc_add, acc_closed, acc_flush, value_at,
	settings, save_due, snapshot,
	parse_arp, parse_nft, parse_nlbw, nft_ruleset, nft_wan_update, same_set,
	pick_interfaces, wan_devices,
	empty_state, check_state, ingest, prune_meta,
	window_sum, range_sum, tz_offset, series_query, series_ring, series, summary
};
