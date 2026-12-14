// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of Wi-Fi quality per device (#355): the signal and link rate of each device and its moves
// from one Wi-Fi link to another, for 24 hours, in RAM only. The cron runner (router/libexec/
// orbo-wifiquality) samples once a minute; `orbo.wifi quality` (router/ucode/orbo-wifi.uc) reads.
//
// A link is an access point this router runs, or an Orbo access point that follows it (#354): a band, a
// network name and the access point's name (`ap`; absent: this router). A minute's samples are averaged
// over 5 minutes, which bounds the file (MAX_DEVICES × 288 points); moves keep the minute.
// No I/O. Installed as /usr/share/ucode/orbo/wifiquality.uc, imported as 'orbo.wifiquality'.

'use strict';

/** Seconds a point covers, and how long points are kept. */
const STEP = 300;
const KEEP = 86400;
/** The devices seen last are kept. */
const MAX_DEVICES = 128;
const MAX_MOVES = 50;
/** Longer without the device: it left and came back, it did not move. */
const GAP = 180;

/** dBm: as the client list's legend (good above -60, weak under -70). */
const GOOD = -60, WEAK = -70;
/** Points before anything is said of a device (a quarter of an hour). */
const ENOUGH = 3;
/** Moves in an hour that make a device "restless". */
const RESTLESS = 6;

const DIR = '/tmp/orbo/wifiquality';

function is_int(v) {
	return type(v) == 'int';
}

/** A ring read back from RAM, or an empty one: { v: 1, links: [{ band, ssid, ap? }], devices: { <mac>: D } }. */
function ring_check(r) {
	if (type(r) != 'object' || r.v != 1 || type(r.links) != 'array' || type(r.devices) != 'object')
		return { v: 1, links: [], devices: {} };

	return r;
}

/** Index of a link in the ring, added when new. */
function link_of(ring, s) {
	for (let i = 0; i < length(ring.links); i++)
		if (ring.links[i].band == s.band && ring.links[i].ssid == s.ssid && ring.links[i].ap == s.ap)
			return i;

	push(ring.links, { band: s.band, ssid: s.ssid, ...(s.ap ? { ap: s.ap } : {}) });

	return length(ring.links) - 1;
}

/** Drops what is too old (or in the future: the clock moved back), then the devices and links beyond. */
function prune(ring, now) {
	const live = (t) => t > now - KEEP && t <= now;

	for (let mac in keys(ring.devices)) {
		const d = ring.devices[mac];

		d.p = filter(d.p, (p) => live(p[0]));
		d.m = slice(filter(d.m, (m) => live(m[0])), -MAX_MOVES);

		if (!length(d.p) || !live(d.at))
			delete ring.devices[mac];
	}

	const extra = length(ring.devices) - MAX_DEVICES;

	if (extra > 0)
		for (let mac in slice(sort(keys(ring.devices), (a, b) => ring.devices[a].at - ring.devices[b].at), 0, extra))
			delete ring.devices[mac];

	// Links nobody used for a day (a renamed network) go; the indexes follow.
	const used = {}, to = {}, links = [];

	for (let mac, d in ring.devices) {
		used[d.l] = true;

		for (let p in d.p)
			used[p[1]] = true;

		for (let m in d.m)
			used[m[1]] = used[m[2]] = true;
	}

	if (length(used) == length(ring.links))
		return;

	for (let i = 0; i < length(ring.links); i++)
		if (used[i]) {
			to[i] = length(links);
			push(links, ring.links[i]);
		}

	ring.links = links;

	for (let mac, d in ring.devices) {
		d.l = to[d.l];

		for (let p in d.p)
			p[1] = to[p[1]];

		for (let m in d.m) {
			m[1] = to[m[1]];
			m[2] = to[m[2]];
		}
	}
}

/** Running average as an integer, `n` values already in `avg`. */
function mean(avg, v, n) {
	const x = (avg * n + v) / (n + 1.0);

	return int(x < 0 ? x - 0.5 : x + 0.5);
}

/**
 * Adds one minute: `stations` = [{ mac, band, ssid, ap?, signal (dBm), rx, tx (Mbit/s) }]. A device D is
 * { at: last seen, l: link, p: [[slot, link, signal, rx, tx, samples]], m: [[time, from, to]] }.
 * A device seen on two links at once (it just moved, the old one has not noticed) counts on the one with
 * the latest frame: the caller lists it once.
 */
function add(ring, stations, now) {
	const slot = now - now % STEP;

	for (let s in stations) {
		// 0: the driver does not say.
		if (!is_int(s.signal) || s.signal >= 0 || s.signal < -120)
			continue;

		const l = link_of(ring, s);
		const d = ring.devices[s.mac] ??= { at: now, l, p: [], m: [] };

		if (d.l != l && now - d.at <= GAP && now >= d.at)
			push(d.m, [now, d.l, l]);

		d.at = now;
		d.l = l;

		const last = d.p[-1];

		if (last?.[0] == slot) {
			last[1] = l;
			last[2] = mean(last[2], s.signal, last[5]);
			last[3] = mean(last[3], s.rx ?? 0, last[5]);
			last[4] = mean(last[4], s.tx ?? 0, last[5]);
			last[5]++;
		}
		else {
			push(d.p, [slot, l, s.signal, s.rx ?? 0, s.tx ?? 0, 1]);
		}
	}

	prune(ring, now);

	return ring;
}

/** The stations of every access point, each device once (the link with the most recent frame). */
function stations_of(radios, lists, norm_mac) {
	const best = {};

	for (let ifname, list in lists)
		for (let s in list ?? []) {
			const mac = norm_mac(s?.mac), r = radios[ifname];

			if (!mac || !r?.band || !r?.ssid)
				continue;

			if (best[mac] && (best[mac].idle <= (s.inactive ?? 0)))
				continue;

			const rate = (v) => is_int(v?.rate) ? int(v.rate / 1000) : 0;

			best[mac] = { mac, band: r.band, ssid: r.ssid, signal: s.signal, rx: rate(s.rx), tx: rate(s.tx), idle: s.inactive ?? 0 };
		}

	return values(best);
}

/** Seconds an access point's report counts: it comes once a minute. */
const FRESH = 150;

/**
 * This router's stations with those of its access points (`reports`: [{ name, at, devices }]), each device
 * once. One that just moved is listed on both for a while: the link with the latest frame wins, a report
 * having aged since it was sent.
 */
function with_access_points(own, reports, now) {
	const best = {};

	for (let s in own)
		best[s.mac] = s;

	for (let r in reports) {
		const age = now - (r?.at ?? 0);

		if (age < 0 || age > FRESH)
			continue;

		for (let s in r.devices ?? []) {
			const idle = s.idle + age * 1000;

			if (!best[s.mac] || idle < best[s.mac].idle)
				best[s.mac] = { ...s, idle, ap: r.name };
		}
	}

	return values(best);
}

function median(list) {
	const s = sort([...list], (a, b) => a - b);

	return length(s) ? s[length(s) >> 1] : null;
}

/**
 * What to say of a device, from its last 24 hours:
 *   restless  moved at least 6 times in the last hour
 *   far       under -70 dBm for the last quarter of an hour, when another access point served it at least
 *             10 dB better within the day: it probably holds on to a far one
 *   weak      under -70 dBm at least half of the time
 *   spotty    under -70 dBm at least a fifth of the time: weak in some places
 *   fair      a median between -70 and -60 dBm
 *   good
 * Null before a quarter of an hour of samples.
 */
function verdict(d, now, links) {
	if (length(d.p) < ENOUGH)
		return null;

	if (length(filter(d.m, (m) => m[0] > now - 3600)) >= RESTLESS)
		return 'restless';

	const recent = slice(d.p, -ENOUGH), here = links?.[d.l]?.ap;

	if (!length(filter(recent, (p) => p[2] >= WEAK || links?.[p[1]]?.ap != here))) {
		const there = median(map(filter(d.p, (p) => links?.[p[1]]?.ap != here), (p) => p[2]));

		if (there != null && there >= median(map(recent, (p) => p[2])) + 10)
			return 'far';
	}

	const weak = length(filter(d.p, (p) => p[2] < WEAK)) * 100 / length(d.p);

	if (weak >= 50)
		return 'weak';

	if (weak >= 20)
		return 'spotty';

	return median(map(d.p, (p) => p[2])) > GOOD ? 'good' : 'fair';
}

/** A device as `orbo.wifi quality` answers it; `full`: with its points and moves. */
function view(ring, mac, now, full) {
	const d = ring.devices[mac];
	const out = {
		mac,
		seen: d.at,
		link: ring.links[d.l],
		signal: d.p[-1][2],
		median: median(map(d.p, (p) => p[2])),
		moves: length(d.m),
		verdict: verdict(d, now, ring.links),
	};

	if (full) {
		out.points = map(d.p, (p) => ({ t: p[0], band: ring.links[p[1]]?.band, ...(ring.links[p[1]]?.ap ? { ap: ring.links[p[1]].ap } : {}), signal: p[2], rx: p[3], tx: p[4] }));
		out.history = map(d.m, (m) => ({ t: m[0], from: ring.links[m[1]], to: ring.links[m[2]] }));
	}

	return out;
}

/** `quality`: every device (the worst first), or one with its history; null: nothing known of it. */
function answer(ring, mac, now) {
	if (mac != null)
		return ring.devices[mac] ? view(ring, mac, now, true) : null;

	const rank = { weak: 0, far: 1, restless: 2, spotty: 3, fair: 4, good: 5 };

	return sort(map(keys(ring.devices), (m) => view(ring, m, now, false)),
		(a, b) => (rank[a.verdict] ?? 6) - (rank[b.verdict] ?? 6) || a.median - b.median || (a.mac < b.mac ? -1 : 1));
}

export { STEP, KEEP, MAX_DEVICES, MAX_MOVES, DIR, ring_check, add, stations_of, with_access_points, verdict, answer };
