// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the channel plan across the user's own access points (#356): channels, widths and transmit
// power so that the main router and the access points that follow it (#354) do not step on each other.
//
//   every router   describes its radios: what they do now, what the driver lists, who is around (`radio_of`)
//   main router    checks what its access points say (`clean`), computes suggestions (`plan`), and sends an
//                  access point the ones the user clicked, checked against its own lists (`problem`)
//   access point   checks them again against its driver before its own safe apply (`order_ops`)
//
// Suggestions only: nothing here is applied without a click. The scoring of the neighbourhood is the channel
// advisor's (orbo.wifi). No I/O. Installed as /usr/share/ucode/orbo/chanplan.uc, imported as 'orbo.chanplan'.

'use strict';

import * as W from 'orbo.wifi';
import * as U from 'orbo.uciops';

/** Asks, reports and orders, in RAM. */
const FILE = '/var/run/orbo/wifiplan.json';

const LABEL = 'Channel plan from the main router';

const BANDS = ['2g', '5g', '6g'];
const WIDTHS = [20, 40, 80, 160, 320];

/** Per report: radios, neighbours of each (the strongest), its own networks. */
const MAX_RADIOS = 4;
const MAX_NETS = 40;
const MAX_OWN = 16;

/** Seconds: a plan is shown, an order waits, a scan counts, an access point may take to answer. */
const TTL = 3600;
const SCAN_TTL = 86400;
const SILENT = 150;

/** Two of the user's own access points in the same air: heavier than strangers, they carry the home's traffic. */
const OWN_FACTOR = 3;
/** 2.4 GHz partial overlap, as in the advisor. */
const ADJACENT = 1.2;
/** Weight of another access point: not looked for yet, looked for and not heard (devices in between hear both). */
const UNKNOWN = 0.6, UNHEARD = 0.2;
/** Halving a channel's width: two access points on half channels rather than one on a radar channel. */
const NARROW = 0.45;
/** A current channel that overlaps its neighbours by nature: 2.4 GHz other than 1, 6, 11, or 40 MHz wide. */
const ODD = 1;
/** A radio only moves for this much, whatever the rest of the plan gains. */
const WORTH = 0.3;
/** Both moves of a pair are tried together up to this many radios in a band (the cost grows as its square). */
const MAX_PAIRS = 6;

/** Power: heard louder than CLOSE (dBm) by another access point of the user's, it is lowered towards TARGET. */
const CLOSE = -55, TARGET = -62;
const MAX_DROP = 10, MIN_DROP = 3;
/** Never under this (dBm). */
const FLOOR = { '2g': 10, '5g': 14, '6g': 14 };

const is_int = (v, lo, hi) => type(v) == 'int' && v >= lo && v <= hi;
const is_mac = (v) => type(v) == 'string' && match(v, /^[0-9A-F]{2}(:[0-9A-F]{2}){5}$/) != null;
const is_radio = (v) => type(v) == 'string' && match(v, /^[A-Za-z0-9_]{1,32}$/) != null;
const arr = (v) => type(v) == 'array' ? v : [];

/** The family of an htmode: HT, VHT, HE or EHT (the band's oldest usual one without). */
function family(htmode, band) {
	return match(type(htmode) == 'string' ? htmode : '', /^(HT|VHT|HE|EHT)[0-9]/)?.[1]
		?? (band == '2g' ? 'HT' : band == '6g' ? 'HE' : 'VHT');
}

/* ── a radio as its router describes it ──────────────────────────────── */

/**
 * [[channel, widest MHz]] the driver lets an access point use in `band`, from `iwinfo freqlist`: nothing that
 * is disabled, or where the regulatory domain forbids to transmit first (NO_IR). No list, no channel: the
 * plan never guesses.
 */
function channels(freqlist, band, fam) {
	const out = [];
	const ok = W.allowed_channels(filter(arr(freqlist), (f) => {
		const flags = arr(f?.flags);

		return !f?.restricted && !('NO_IR' in flags) && !('NO_20MHZ' in flags) && !('NO_HE' in flags && fam in ['HE', 'EHT']);
	}), band) ?? [];

	for (let ch in ok) {
		let flags = [];

		// A dual-band phy lists the same number in 2.4 and 6 GHz: the frequency tells.
		for (let f in freqlist)
			if (f?.channel == ch && f.mhz == W.freq(band, ch))
				flags = arr(f.flags);

		const upper = band != '2g' && int((ch - (band == '6g' ? 1 : ch >= 149 ? 149 : 36)) / 4) % 2;
		const no40 = band == '2g' ? ('NO_HT40+' in flags && 'NO_HT40-' in flags) : (upper ? 'NO_HT40-' : 'NO_HT40+') in flags;

		push(out, [ch, no40 ? 20 : 'NO_80MHZ' in flags ? 40 : 'NO_160MHZ' in flags ? 80 : 320]);
	}

	return out;
}

/**
 * One radio: { radio, band, channel, width, widths, chans, power?, powers, pinned?, own, nets, age? }.
 *   r        { name, band, htmode, modes: [mode of each interface] }
 *   info     `iwinfo info` of its access point; `lists`: { freq, power } results of freqlist and txpowerlist
 *   bssids   of all its interfaces; `entry`: its last scan (orbo.wifi's cache), `age` seconds old, or null
 * Null when it says no channel (off).
 */
function radio_of(r, info, lists, bssids, entry, age) {
	if (!(r.band in BANDS) || !is_int(info?.channel, 1, 253))
		return null;

	const fam = family(r.htmode ?? info.htmode, r.band);
	const width = W.width_of(info.htmode ?? r.htmode);
	const out = {
		radio: r.name, band: r.band, channel: info.channel, width,
		widths: filter(WIDTHS, (w) => `${fam}${w}` in arr(info.htmodes)),
		chans: channels(lists.freq, r.band, fam),
		powers: [],
		own: slice(uniq(filter(map(bssids, (b) => uc(b ?? '')), is_mac)), 0, MAX_OWN),
		nets: [],
	};

	// An antenna gain the driver adds itself: which number to set is then unclear, so power is left alone.
	if (!info.txpower_offset && is_int(info.txpower, 1, 40)) {
		out.power = info.txpower;
		out.powers = sort(uniq(filter(map(arr(lists.power), (p) => p?.dbm), (d) => is_int(d, 0, 40))), (a, b) => a - b);
	}

	// The mesh link must keep the channel of the other end, an uplink the one of its router.
	if ('mesh' in r.modes)
		out.pinned = 'mesh';
	else if (length(filter(r.modes, (m) => m != 'ap')))
		out.pinned = 'uplink';

	if (entry && is_int(age, 0, SCAN_TTL)) {
		out.age = age;
		out.nets = map(filter(slice(entry.results, 0, MAX_NETS), (n) => is_mac(n.bssid)),
			(n) => [n.bssid, n.channel, n.width ?? 20, n.sec ?? 0, n.signal]);
	}

	return out;
}

/** Radios received from an access point: only what is well formed, rebuilt field by field. */
function clean(list) {
	const out = [], seen = {};

	for (let r in slice(arr(list), 0, MAX_RADIOS)) {
		if (!is_radio(r?.radio) || seen[r.radio] || !(r.band in BANDS) || !is_int(r.channel, 1, 253) || !(r.width in WIDTHS))
			continue;

		seen[r.radio] = true;

		const c = {
			radio: r.radio, band: r.band, channel: r.channel, width: r.width,
			widths: filter(WIDTHS, (w) => w in arr(r.widths)),
			chans: filter(slice(arr(r.chans), 0, 80), (x) => type(x) == 'array' && length(x) == 2 && is_int(x[0], 1, 253) && x[1] in WIDTHS),
			powers: filter(slice(arr(r.powers), 0, 41), (p) => is_int(p, 0, 40)),
			own: filter(slice(arr(r.own), 0, MAX_OWN), is_mac),
			nets: filter(slice(arr(r.nets), 0, MAX_NETS), (n) => type(n) == 'array' && length(n) == 5 && is_mac(n[0]) &&
				is_int(n[1], 1, 253) && n[2] in WIDTHS && is_int(n[3], -1, 1) && is_int(n[4], -120, 0)),
		};

		if (is_int(r.power, 1, 40))
			c.power = r.power;

		if (r.pinned in ['mesh', 'uplink'])
			c.pinned = r.pinned;

		if (is_int(r.age, 0, SCAN_TTL))
			c.age = r.age;

		push(out, c);
	}

	return out;
}

/** Whether the driver lets radio `r` use `width` MHz with `ch` as its primary channel. */
function fits(r, ch, width) {
	if (r.band == '2g' && width != 20)
		return false;

	for (let c in W.channels_of(r.band, ch, width))
		if (!length(filter(r.chans, (x) => x[0] == c && x[1] >= width)))
			return false;

	return true;
}

/* ── the plan ────────────────────────────────────────────────────────── */

const overlap = (a, b) => a.lo < b.hi && b.lo < a.hi;

/** What the neighbours cost on a channel: the advisor's scoring (orbo.wifi score). */
function load_of(band, ch, width, nets) {
	const s = W.span(band, ch, width);
	let load = 0;

	for (let n in nets)
		if (W.overlap(s, n.span))
			load += n.weight * (n.channel == ch ? 1 : band == '2g' ? ADJACENT : 0.5);

	return load;
}

/** The choices of a radio: { ch, width, lo, hi, dfs, base: their cost whatever the others do }; the first is as it is now. */
function choices(node) {
	const r = node.r, band = r.band, out = [];

	const add = (ch, width, extra) => {
		const s = W.span(band, ch, width), block = W.channels_of(band, ch, width);
		const dfs = length(filter(block, (c) => W.is_dfs(band, c))) > 0;
		let base = load_of(band, ch, width, node.nets) + extra;

		if (dfs)
			base += W.DFS_PENALTY;

		if (length(filter(block, (c) => W.is_weather(band, c))))
			base += W.WEATHER_PENALTY;

		push(out, { ch, width, lo: s[0], hi: s[1], dfs, base });
	};

	add(r.channel, r.width, band == '2g' && (!(r.channel in [1, 6, 11]) || r.width != 20) ? ODD : 0);

	if (node.pinned)
		return out;

	for (let width in (band == '2g' ? [20] : filter(r.widths, (w) => w <= r.width))) {
		const best = {};

		for (let x in r.chans) {
			const ch = x[0];

			if (!fits(r, ch, width) || (band == '2g' && !(ch in [1, 6, 11])) || (band == '6g' && !W.is_psc(ch)))
				continue;

			const block = W.channels_of(band, ch, width);

			// Weather radar: a 10-minute check in Europe, never worth it.
			if (length(filter(block, (c) => W.is_weather(band, c))))
				continue;

			// One primary channel per block: the calmest, the current one when it is as good.
			const load = load_of(band, ch, width, node.nets), k = block[0], b = best[k];

			if (!b || load < b[1] || (load == b[1] && ch == r.channel))
				best[k] = [ch, load];
		}

		let extra = 0;

		for (let w = width; w < r.width && band != '2g'; w *= 2)
			extra += NARROW;

		for (let k, b in best)
			if (b[0] != r.channel || width != r.width)
				add(b[0], width, extra);
	}

	return out;
}

/** The loudest `to` hears `from`, in dBm, or null. */
function heard(to, from) {
	let s = null;

	for (let n in to.nets)
		if (n[0] in from.own && (s == null || n[4] > s))
			s = n[4];

	return s;
}

/** How much two radios of the user's disturb each other in the same air. */
function closeness(a, b) {
	if (a.router == b.router)
		return OWN_FACTOR;

	const x = heard(a.r, b.r), y = heard(b.r, a.r);

	if (x == null && y == null)
		return OWN_FACTOR * (a.r.age != null || b.r.age != null ? UNHEARD : UNKNOWN);

	return OWN_FACTOR * W.weight(max(x ?? -120, y ?? -120));
}

/** Chooses for every radio of one band; returns the index of each one's choice. */
function solve(nodes) {
	const n = length(nodes), band = nodes[0].r.band, near = [], all = map(nodes, choices);

	for (let i = 0; i < n; i++) {
		near[i] = [];

		for (let j = 0; j < n; j++)
			near[i][j] = i == j ? 0 : j < i ? near[j][i] : closeness(nodes[i], nodes[j]);
	}

	const between = (i, a, j, b) => !overlap(a, b) ? 0 : near[i][j] * (band == '2g' && a.ch != b.ch ? ADJACENT : 1);

	/** Cost of choice `a` for radio i, the others being as in `sel` (null: not placed yet). */
	const cost = (sel, i, a, but) => {
		let c = a.base;

		for (let j = 0; j < n; j++)
			if (j != i && j != but && sel[j] != null)
				c += between(i, a, j, all[j][sel[j]]);

		return c;
	};

	const total = (sel) => {
		let c = 0;

		for (let i = 0; i < n; i++) {
			c += all[i][sel[i]].base;

			for (let j = 0; j < i; j++)
				c += between(i, all[i][sel[i]], j, all[j][sel[j]]);
		}

		return c;
	};

	const place = (sel, i) => {
		let best = sel[i], c = best != null ? cost(sel, i, all[i][best]) : null, moved = false;

		for (let k = 0; k < length(all[i]); k++) {
			const x = cost(sel, i, all[i][k]);

			if (c == null || x < c - 0.001) {
				c = x;
				best = k;
				moved = true;
			}
		}

		sel[i] = best;

		return moved;
	};

	const place_two = (sel, i, j) => {
		const bases = map(all[j], (b) => cost(sel, j, b, i));
		let c = cost(sel, i, all[i][sel[i]], j) + bases[sel[j]] + between(i, all[i][sel[i]], j, all[j][sel[j]]);
		let best = null;

		for (let k = 0; k < length(all[i]); k++) {
			const mine = cost(sel, i, all[i][k], j);

			if (mine >= c)
				continue;

			for (let l = 0; l < length(all[j]); l++) {
				const x = mine + bases[l];

				if (x < c - 0.001 && x + between(i, all[i][k], j, all[j][l]) < c - 0.001) {
					c = x + between(i, all[i][k], j, all[j][l]);
					best = [k, l];
				}
			}
		}

		if (best) {
			sel[i] = best[0];
			sel[j] = best[1];
		}

		return best != null;
	};

	const settle = (sel) => {
		for (let pass = 0, moved = true; moved && pass < 10; pass++) {
			moved = false;

			for (let i = 0; i < n; i++)
				moved = place(sel, i) || moved;

			for (let i = 0; !moved && n <= MAX_PAIRS && i < n; i++)
				for (let j = i + 1; j < n; j++)
					moved = place_two(sel, i, j) || moved;
		}

		return sel;
	};

	const now = map(nodes, () => 0);
	const fresh = map(nodes, (x) => x.pinned ? 0 : null);

	for (let i = 0; i < n; i++)
		if (fresh[i] == null)
			place(fresh, i);

	let sel = settle([...now]);
	const other = settle(fresh);

	if (total(other) < total(sel) - 0.001)
		sel = other;

	// Nobody moves for nothing: a radio whose own move brings little stays, then the whole must be worth it.
	for (let i = 0; i < n; i++)
		if (sel[i] && cost(sel, i, all[i][0]) - cost(sel, i, all[i][sel[i]]) < WORTH)
			sel[i] = 0;

	if (total(now) - total(sel) < W.HYSTERESIS)
		sel = now;

	return map(sel, (k, i) => all[i][k]);
}

/** The power to give `node` (dBm, one the driver lists), or null: only ever lower than now. */
function quieter(node, nodes) {
	const r = node.r;
	let loud = null;

	if (r.power == null || node.pinned in ['mesh', 'uplink'])
		return null;

	for (let o in nodes) {
		const s = o.router != node.router ? heard(o.r, r) : null;

		if (s != null && (loud == null || s > loud))
			loud = s;
	}

	if (loud == null || loud <= CLOSE)
		return null;

	const want = max(FLOOR[r.band], r.power - min(loud - TARGET, MAX_DROP));
	const p = filter(r.powers, (x) => x <= want && x >= FLOOR[r.band])[-1];

	return p != null && r.power - p >= MIN_DROP ? p : null;
}

/**
 * `routers`: [{ name, radios: [radio_of() or clean()] }]. Returns, for each, its radios as the screen shows
 * them: { radio, band, channel, width, power?, pinned?, with?, to?, dfs? }.
 *   with     names of the user's other routers in the same air now
 *   to       what is suggested: { channel, width } together, and/or { power }; absent: keep
 *   dfs      the suggested channel needs a radar check
 *   pinned   why the channel is left alone: `mesh`, `uplink`, `no-list` (the driver gives no channel list),
 *            `no-scan` (never looked around: it is on a radar channel; still moved off another one of the user's)
 * `only_now`: without suggestions (not everybody has answered yet).
 */
function plan(routers, only_now) {
	const out = map(routers, () => []), mine = {};

	for (let x in routers)
		for (let r in x.radios)
			for (let b in r.own)
				mine[b] = true;

	for (let band in BANDS) {
		const nodes = [];

		for (let i, x in routers)
			for (let r in x.radios)
				if (r.band == band)
					push(nodes, { router: i, name: x.name, r, pinned: r.pinned });

		if (!length(nodes))
			continue;

		for (let a in nodes) {
			// A radio that could not look around takes what the others saw.
			let nets = a.r.nets;

			if (a.r.age == null) {
				const seen = {};

				for (let o in nodes)
					for (let n in o.r.nets)
						if (!seen[n[0]] || seen[n[0]][4] < n[4])
							seen[n[0]] = n;

				nets = values(seen);
			}

			a.nets = map(filter(nets, (n) => !mine[n[0]]),
				(n) => ({ channel: n[1], span: W.span(band, n[1], n[2], n[3] || null), weight: W.weight(n[4]) }));

			const s = W.span(band, a.r.channel, a.r.width);

			a.with = uniq(map(filter(nodes, (o) => o != a && o.router != a.router && W.overlap(s, W.span(band, o.r.channel, o.r.width))), (o) => o.name));

			if (!a.pinned && !length(a.r.chans))
				a.pinned = 'no-list';
			else if (!a.pinned && a.r.age == null && !length(a.with))
				a.pinned = 'no-scan';
		}

		const chosen = only_now ? [] : solve(nodes);

		for (let i, a in nodes) {
			const c = chosen[i], r = a.r, v = { radio: r.radio, band, channel: r.channel, width: r.width };
			const power = only_now ? null : quieter(a, nodes), to = {};

			if (r.power != null)
				v.power = r.power;

			if (a.pinned)
				v.pinned = a.pinned;

			if (length(a.with))
				v.with = a.with;

			if (c && (c.ch != r.channel || c.width != r.width)) {
				to.channel = c.ch;
				to.width = c.width;

				if (c.dfs)
					v.dfs = true;
			}

			if (power != null)
				to.power = power;

			if (length(to))
				v.to = to;

			push(out[a.router], v);
		}
	}

	return out;
}

/* ── orders ──────────────────────────────────────────────────────────── */

/**
 * What is wrong with an order for `radios` (radio_of() or clean()), or null. An order is [{ radio, channel?
 * with width, power? }]: only what the driver lists, never wider or louder than now, never a radio that
 * carries a link. Checked on both ends: `empty`, `radio`, `pinned`, `channel`, `width`, `power`.
 */
function problem(order, radios) {
	if (type(order) != 'array' || !length(order) || length(order) > MAX_RADIOS)
		return 'empty';

	const seen = {};

	for (let o in order) {
		const r = is_radio(o?.radio) ? filter(radios, (x) => x.radio == o.radio)[0] : null;

		if (!r || seen[o.radio])
			return 'radio';

		seen[o.radio] = true;

		if (r.pinned)
			return 'pinned';

		if (o.channel == null && o.width == null && o.power == null)
			return 'empty';

		if (o.channel != null || o.width != null) {
			if (!(o.width in WIDTHS) || !(o.width in r.widths) || o.width > r.width)
				return 'width';

			if (!is_int(o.channel, 1, 253) || !fits(r, o.channel, o.width))
				return 'channel';
		}

		if (o.power != null && (!is_int(o.power, FLOOR[r.band], 40) || !(o.power in r.powers) || (r.power != null && o.power > r.power)))
			return 'power';
	}

	return null;
}

/** An order as stored and sent: its known fields only. */
function order_of(list) {
	return map(list, (o) => {
		const v = { radio: o.radio };

		for (let k in ['channel', 'width', 'power'])
			if (o[k] != null)
				v[k] = o[k];

		return v;
	});
}

/** Ops of a checked order on this router's config; `b`: orbo.uciops builder. */
function order_ops(b, order) {
	for (let o in order) {
		const s = b.cfg.wireless?.[o.radio], v = {};

		if (s?.['.type'] != 'wifi-device')
			continue;

		if (o.channel != null) {
			v.channel = `${o.channel}`;
			v.htmode = `${family(U.opt(s, 'htmode'), U.opt(s, 'band'))}${o.width}`;
		}

		if (o.power != null)
			v.txpower = `${o.power}`;

		b.set('wireless', o.radio, v);
	}
}

/** Whether every radio of `order` runs on the channel it was given (`radios`: described again after the change). */
function settled(order, radios) {
	for (let o in order)
		if (!length(filter(arr(radios), (r) => r.radio == o.radio && (o.channel == null || r.channel == o.channel))))
			return false;

	return true;
}

/* ── main router: asks, reports, orders ──────────────────────────────── */

/** The state in RAM: { ask?: { id, at }, reports: { <peer>: { ask, at, radios } }, orders: { <peer>: { id, at, radios, state? } } }. */
function state_of(s) {
	s = type(s) == 'object' ? s : {};
	s.reports ??= {};
	s.orders ??= {};

	return s;
}

/** The user wants a plan: every access point is asked to look around. What was sent and not applied yet stays. */
function ask(s, id, now) {
	s.ask = { id, at: now };
	s.reports = {};

	for (let p in keys(s.orders))
		if (s.orders[p].state)
			delete s.orders[p];
}

const live = (at, now, ttl) => type(at) == 'int' && now >= at && now - at < ttl;

/** What the reply to access point `peer` carries: { look?: ask id, plan?: { id, radios } }. */
function to_send(s, peer, now) {
	const out = {}, o = s.orders[peer];

	if (s.ask && live(s.ask.at, now, TTL) && s.reports[peer]?.ask != s.ask.id)
		out.look = s.ask.id;

	if (o && !o.state && live(o.at, now, TTL))
		out.plan = { id: o.id, radios: o.radios };

	return out;
}

const RESULTS = ['ok', 'failed', 'refused'];

/** Records what access point `peer` said: `msg` { report?: { ask, radios }, order?: { id, state } }. True: something changed. */
function heard_from(s, peer, msg, now) {
	let changed = false;

	// Nothing is kept that was not asked for.
	if (s.ask && msg.report?.ask == s.ask.id) {
		s.reports[peer] = { ask: s.ask.id, at: now, radios: clean(msg.report.radios) };
		changed = true;
	}

	const o = s.orders[peer];

	if (o && msg.order?.id == o.id && msg.order.state in RESULTS && o.state != msg.order.state) {
		o.state = msg.order.state;
		changed = true;
	}

	return changed;
}

/**
 * The plan as the screen shows it. `own`: { name, radios } of this router; `peers`: [{ id, name, away }].
 * { routers: [] } when nobody asked in the last hour. `waiting`: an access point is still looking around;
 * suggestions come once all have answered, or are too late (`silent`).
 */
function view(s, own, peers, now) {
	if (!s.ask || !live(s.ask.at, now, TTL))
		return { waiting: false, routers: [] };

	const list = [{ name: own.name, state: 'ok', radios: own.radios }];

	for (let p in peers) {
		const r = s.reports[p.id], o = s.orders[p.id];
		const x = { id: p.id, name: p.name, state: r ? 'ok' : p.away || now - s.ask.at > SILENT ? 'silent' : 'waiting', radios: r?.radios ?? [] };

		if (o && (o.state || live(o.at, now, TTL)))
			x.order = o.state ?? 'sent';

		push(list, x);
	}

	const waiting = length(filter(list, (x) => x.state == 'waiting')) > 0;
	const shown = plan(list, waiting);

	return {
		looked: s.ask.at,
		waiting,
		routers: map(list, (x, i) => ({ ...x, radios: shown[i] })),
	};
}

export {
	FILE, LABEL, TTL, SILENT, MAX_NETS,
	channels, radio_of, clean, fits, plan, problem, order_of, order_ops, settled,
	state_of, ask, to_send, heard_from, view
};
