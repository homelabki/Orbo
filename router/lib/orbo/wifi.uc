// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the Wi-Fi scan and channel advisor (rpcd plugin router/ucode/orbo-wifi.uc):
// htmode widths, channel spans, the DFS guard, scan-result normalisation, the 5-minute cache
// decision and channel scoring. No I/O and no native modules, so router/tests/unit/ can run it
// with a plain ucode build. Installed as /usr/share/ucode/orbo/wifi.uc, imported as 'orbo.wifi'.

'use strict';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 (85922056) fails to
// parse `export function` declarations in modules.

/** Seconds a scan stays fresh: within it, `scan` and `advise` answer from the cache. */
const CACHE_TTL = 300;

/** Seconds after a scan during which even `force` answers from the cache (no scan storms). */
const FORCE_MIN = 30;

/** Neighbours kept per radio (strongest first). */
const MAX_RESULTS = 256;

/** A move is only advised when it lowers the load by at least this much (about one strong network). */
const HYSTERESIS = 0.75;

/**
 * Extra load for a DFS channel: every move onto it pauses the radio for the 1-minute radar check,
 * and a radar hit moves it away again. Above the hysteresis, so an empty DFS channel never wins
 * over an empty non-DFS one.
 */
const DFS_PENALTY = 1;

/** Further load for 5 GHz 120–128 (weather radar: the radar check lasts 10 min in Europe). */
const WEATHER_PENALTY = 1.5;

/**
 * 5/6 GHz: a neighbour on a different primary channel inside our span (or whose span covers our
 * primary). Blocks are aligned, so any overlap puts one primary inside the other's span.
 */
const SECONDARY_FACTOR = 0.5;

/** Load factor for a partially overlapping 2.4 GHz neighbour (adjacent-channel interference). */
const ADJACENT_FACTOR = 1.2;

const BAND_NUM = { '2g': 2, '5g': 5, '6g': 6 };

/** Frequency ranges (MHz) of each band, to split a dual-band phy's freqlist. */
const BAND_MHZ = { '2g': [2400, 2500], '5g': [5150, 5925], '6g': [5925, 7125] };

/* ── channels and spans ──────────────────────────────────────────────── */

function freq(band, ch) {
	if (band == '2g')
		return ch == 14 ? 2484 : 2407 + 5 * ch;

	if (band == '6g')
		return 5950 + 5 * ch;

	return 5000 + 5 * ch;
}

/** Channel width in MHz from an OpenWrt htmode (HT20, VHT80, HE160, EHT320, NOHT). Default 20. */
function width_of(htmode) {
	const m = match(type(htmode) == 'string' ? htmode : '', /^(HT|VHT|HE|EHT)(20|40|80|160|320)[+-]?$/);

	return m ? +m[2] : 20;
}

/** 5 GHz channels behind a radar check (DFS): U-NII-2A and U-NII-2C. */
function is_dfs(band, ch) {
	return band == '5g' && ch >= 52 && ch <= 144;
}

function is_weather(band, ch) {
	return band == '5g' && ch >= 120 && ch <= 128;
}

/** 6 GHz preferred scanning channels (where 6 GHz-only clients look first). */
function is_psc(ch) {
	return ch >= 5 && ch <= 229 && (ch - 5) % 16 == 0;
}

/**
 * 20 MHz channels covered by a channel of `width` MHz whose primary is `ch`.
 * 5 and 6 GHz use the aligned blocks of the standard; 2.4 GHz 40 MHz extends `sec` (+1 above,
 * -1 below, default above up to channel 7) by 4 channels.
 */
function channels_of(band, ch, width, sec) {
	const n = max(1, int(min(width, 320) / 20));

	if (band == '2g') {
		if (n == 1)
			return [ch];

		sec ??= ch <= 7 ? 1 : -1;

		return sec > 0 ? [ch, ch + 4] : [ch - 4, ch];
	}

	const base = band == '6g' ? 1 : (ch >= 149 ? 149 : 36);
	const start = base + int((ch - base) / (4 * n)) * 4 * n;
	const out = [];

	for (let i = 0; i < n; i++)
		push(out, start + 4 * i);

	return out;
}

/** [low, high] MHz occupied by a channel. */
function span(band, ch, width, sec) {
	const c = channels_of(band, ch, width, sec);

	return [freq(band, c[0]) - 10, freq(band, c[length(c) - 1]) + 10];
}

function overlap(a, b) {
	return a[0] < b[1] && b[0] < a[1];
}

/**
 * Why a scan on this radio must not run, or null. A scan makes the radio leave its channel; on a
 * DFS channel that can break the radar watch and drop every client for at least a minute, so a
 * 5 GHz radio whose span touches a DFS channel is never scanned.
 */
function scan_blocker(band, ch, width) {
	if (band != '5g' || type(ch) != 'int')
		return null;

	for (let c in channels_of(band, ch, width))
		if (is_dfs(band, c))
			return 'dfs';

	return null;
}

/* ── scan results ────────────────────────────────────────────────────── */

/** Width in MHz a neighbour announces (rpcd iwinfo: ht_operation, vht_operation). */
function result_width(r) {
	const vw = r?.vht_operation?.channel_width;

	if (vw == 160 || vw == 8080)
		return 160;

	if (vw == 80)
		return 80;

	const off = r?.ht_operation?.secondary_channel_offset;

	if (off == 'above' || off == 'below')
		return 40;

	return 20;
}

function result_sec(r) {
	const off = r?.ht_operation?.secondary_channel_offset;

	return off == 'above' ? 1 : off == 'below' ? -1 : null;
}

/** rpcd `iwinfo scan` results → the ScanResult list the UI gets: valid, strongest first, capped. */
function normalize(results, band) {
	let out = [];

	for (let r in (type(results) == 'array' ? results : [])) {
		if (type(r) != 'object' || type(r.bssid) != 'string' || type(r.channel) != 'int' || r.channel <= 0)
			continue;

		const e = {
			bssid: uc(r.bssid),
			mode: type(r.mode) == 'string' ? r.mode : 'Master',
			channel: r.channel,
			signal: type(r.signal) == 'int' ? r.signal : -100,
			band: type(r.band) == 'int' ? r.band : BAND_NUM[band],
			width: result_width(r),
		};

		if (type(r.ssid) == 'string' && length(r.ssid))
			e.ssid = r.ssid;

		if (type(r.mhz) == 'int')
			e.mhz = r.mhz;

		if (type(r.quality) == 'int')
			e.quality = r.quality;

		if (type(r.quality_max) == 'int')
			e.quality_max = r.quality_max;

		const sec = result_sec(r);

		if (sec != null)
			e.sec = sec;

		if (type(r.encryption) == 'object') {
			const enc = { enabled: !!r.encryption.enabled };

			for (let k in ['wpa', 'authentication', 'ciphers'])
				if (type(r.encryption[k]) == 'array')
					enc[k] = r.encryption[k];

			e.encryption = enc;
		}

		push(out, e);
	}

	out = sort(out, (a, b) => b.signal - a.signal || (a.bssid < b.bssid ? -1 : a.bssid > b.bssid ? 1 : 0));

	return length(out) > MAX_RESULTS ? slice(out, 0, MAX_RESULTS) : out;
}

/* ── cache ───────────────────────────────────────────────────────────── */

/** Seconds since the entry was scanned, or null when there is none (or the clock went back). */
function age(entry, now) {
	if (type(entry?.at) != 'int' || now < entry.at)
		return null;

	return now - entry.at;
}

function fresh(entry, now) {
	const a = age(entry, now);

	return a != null && a < CACHE_TTL;
}

/** 'cache' or 'scan': the cache answers while fresh, and `force` only rescans after FORCE_MIN s. */
function decide(entry, now, force) {
	const a = age(entry, now);

	if (a == null || a >= CACHE_TTL)
		return 'scan';

	return force && a >= FORCE_MIN ? 'scan' : 'cache';
}

/* ── regulatory ──────────────────────────────────────────────────────── */

function range(from, to, step) {
	const out = [];

	for (let c = from; c <= to; c += step)
		push(out, c);

	return out;
}

/** Countries whose 5 GHz plan adds 144 and 149–165 and whose 6 GHz plan goes up to 233. */
const WIDE_PLAN = ['US', 'CA', 'AU', 'NZ', 'BR', 'KR', 'TW', 'SG', 'MX', 'CL', 'AR', 'SA', 'AE'];

/**
 * Channels when the driver gives no freqlist (rare): a conservative set for the band, widened
 * only for countries known to allow more. Never wider than what the country allows.
 */
function default_channels(band, country) {
	const wide = country in WIDE_PLAN;

	if (band == '2g')
		return range(1, (country == 'US' || country == 'CA') ? 11 : 13, 1);

	if (band == '6g')
		return range(1, wide ? 233 : 93, 4);

	return wide
		? [...range(36, 64, 4), ...range(100, 144, 4), ...range(149, 165, 4)]
		: [...range(36, 64, 4), ...range(100, 140, 4)];
}

/**
 * rpcd `iwinfo freqlist` results → the channels of `band` the regulatory domain allows, sorted.
 * Null when the list is missing or has nothing in this band (the caller then uses the defaults).
 */
function allowed_channels(freqlist, band) {
	const lim = BAND_MHZ[band];
	const seen = {}, out = [];

	if (!lim || type(freqlist) != 'array')
		return null;

	for (let f in freqlist) {
		if (type(f?.channel) != 'int' || type(f?.mhz) != 'int' || f.mhz < lim[0] || f.mhz >= lim[1])
			continue;

		if (f.disabled || (type(f.flags) == 'array' && index(f.flags, 'DISABLED') >= 0))
			continue;

		if (!seen[f.channel]) {
			seen[f.channel] = true;
			push(out, f.channel);
		}
	}

	return length(out) ? sort(out, (a, b) => a - b) : null;
}

/* ── scoring ─────────────────────────────────────────────────────────── */

/** How much a neighbour heard at `signal` dBm weighs: 1 at -50 dBm or stronger, 0.1 at -91 or weaker. */
function weight(signal) {
	if (type(signal) != 'int')
		return 0.5;

	return max(0.1, min(1, (signal + 95) / 45.0));
}

function round2(x) {
	return int(x * 100 + (x >= 0 ? 0.5 : -0.5)) / 100.0;
}

/** Channels the advisor may recommend (the chart shows every allowed one). */
function is_candidate(band, ch, width, allowed) {
	if (band == '2g')
		return ch == 1 || ch == 6 || ch == 11;

	if (band == '6g' && !is_psc(ch))
		return false;

	for (let c in channels_of(band, ch, width))
		if (!(c in allowed))
			return false;

	return true;
}

/**
 * Scores every allowed channel for a radio and picks one.
 *   radio:   { band: '2g'|'5g'|'6g', channel: int (current), width: MHz, own?: [bssid] }
 *   results: normalized scan results (normalize())
 *   allowed: allowed 20 MHz channels (allowed_channels() or default_channels())
 * Load of a channel = Σ over overlapping neighbours of weight(signal) × factor, plus the DFS and
 * weather-radar penalties. Factor: 1 on the same primary channel; on 2.4 GHz ADJACENT_FACTOR for a
 * partial overlap; on 5/6 GHz SECONDARY_FACTOR for an overlap on a different primary.
 * score = round(100 / (1 + load)): 100 = empty channel.
 */
function score(radio, results, allowed) {
	const band = radio.band, width = radio.width ?? 20, cur = radio.channel;
	const own = {};

	for (let b in radio.own ?? [])
		own[uc(b)] = true;

	const nb = filter(results ?? [], (r) => !own[r.bssid]);

	for (let r in nb)
		r._span = span(band, r.channel, r.width ?? 20, r.sec);

	const chans = [...allowed];

	if (type(cur) == 'int' && !(cur in chans))
		push(chans, cur);

	const rows = [];

	for (let ch in sort(chans, (a, b) => a - b)) {
		const mine = span(band, ch, width);
		let load = 0, networks = 0, overlapping = 0;

		for (let r in nb) {
			if (r.channel == ch)
				networks++;

			if (!overlap(mine, r._span))
				continue;

			overlapping++;

			const f = r.channel == ch ? 1 : band == '2g' ? ADJACENT_FACTOR : SECONDARY_FACTOR;

			load += weight(r.signal) * f;
		}

		const block = channels_of(band, ch, width);
		const dfs = length(filter(block, (c) => is_dfs(band, c))) > 0;

		if (dfs)
			load += DFS_PENALTY;

		if (length(filter(block, (c) => is_weather(band, c))))
			load += WEATHER_PENALTY;

		const row = {
			channel: ch,
			networks,
			overlapping,
			load: round2(load),
			score: int(100.0 / (1 + load) + 0.5),
			dfs,
			candidate: (ch in allowed) && is_candidate(band, ch, width, allowed),
		};

		if (ch == cur)
			row.current = true;

		push(rows, row);
	}

	for (let r in nb)
		delete r._span;

	const cands = filter(rows, (r) => r.candidate);
	const current = filter(rows, (r) => r.current)[0];

	if (!length(cands))
		return { action: 'keep', reason: 'no-candidate', recommended: cur, channels: rows };

	const best = sort([...cands], (a, b) =>
		(a.load - b.load) || ((b.current ? 1 : 0) - (a.current ? 1 : 0)) || ((a.dfs ? 1 : 0) - (b.dfs ? 1 : 0)) || (a.channel - b.channel))[0];

	let action = 'switch', reason = 'less-crowded', pick = best;

	if (current?.candidate) {
		if (best.channel == current.channel) {
			action = 'keep';
			reason = 'least-crowded';
		}
		else if (current.load - best.load < HYSTERESIS) {
			action = 'keep';
			reason = 'within-margin';
			pick = current;
		}
	}
	else if (current) {
		reason = 'not-recommended';
	}

	pick.recommended = true;

	return { action, reason, recommended: pick.channel, channels: rows };
}

export {
	CACHE_TTL,
	FORCE_MIN,
	MAX_RESULTS,
	HYSTERESIS,
	DFS_PENALTY,
	WEATHER_PENALTY,
	freq,
	width_of,
	is_dfs,
	is_weather,
	is_psc,
	channels_of,
	span,
	overlap,
	scan_blocker,
	result_width,
	normalize,
	age,
	fresh,
	decide,
	default_channels,
	allowed_channels,
	weight,
	score
};
