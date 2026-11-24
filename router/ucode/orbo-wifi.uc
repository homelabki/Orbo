// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wifi`, the Wi-Fi scan and channel advisor (docs/api.md, #45).
//
// Radios come from netifd (`network.wireless status`, synchronous). Everything else goes through
// rpcd's own `iwinfo` object, which lives in this process: those calls are asynchronous
// (conn.defer) and the method replies later through req.reply(), like orbo-apply.uc does for `uci`.
//
// A scan makes a radio leave its channel for a moment. On a 5 GHz DFS channel that can break the
// radar watch and drop every client, so such radios are never scanned: they answer from the cache,
// or with nothing, and `skipped: "dfs"` says why. Results are cached per radio for 5 minutes in
// /var/run/orbo/wifi-scan.json; `force` rescans only when the cache is at least 30 s old.
// Scoring lives in router/lib/orbo/wifi.uc (pure, unit-tested on the host).

'use strict';

import { open, readfile, rename, mkdir } from 'fs';
import { connect } from 'ubus';
import * as W from 'orbo.wifi';

const STATE_DIR = getenv('ORBO_STATE_DIR') ?? '/var/run/orbo';
const CACHE_FILE = `${STATE_DIR}/wifi-scan.json`;

const RADIO_NAME = /^[A-Za-z0-9_]{1,32}$/;

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

/** Scans in flight, per radio: callbacks waiting for the same scan (two tabs never scan twice). */
const inflight = {};

function bus() {
	conn ??= connect(null, 30);
	return conn;
}

/* ── cache file ──────────────────────────────────────────────────────── */

function load() {
	let c = null;

	try {
		c = json(readfile(CACHE_FILE) ?? 'null');
	}
	catch (e) {
		c = null;
	}

	return type(c) == 'object' ? c : {};
}

function save(c) {
	mkdir(STATE_DIR, 0700);

	const tmp = `${CACHE_FILE}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(sprintf('%J', c));
	f.close();

	return rename(tmp, CACHE_FILE);
}

/* ── request plumbing ────────────────────────────────────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout).
	}
}

function fail(ctx, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

function report(ctx, e) {
	warn(`orbo.wifi: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
	fail(ctx, 'unknown', `${e}`);
}

function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		report(ctx, e);
	}
}

/** Asynchronous call to rpcd's `iwinfo` object; cb(rc, data) runs exactly once. */
function icall(ctx, method, args, cb) {
	let called = false;

	const once = (rc, data) => {
		if (called)
			return;

		called = true;
		guard(ctx, () => cb(rc, data));
	};

	let d = null;

	try {
		d = bus().defer('iwinfo', method, args, once);
	}
	catch (e) {
		d = null;
	}

	if (!d && !called) {
		conn = null;
		once(UBUS_STATUS_CONNECTION_FAILED, null);
	}
}

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false };

		try {
			fn(ctx, req.args ?? {});
		}
		catch (e) {
			report(ctx, e);
		}

		return ctx.done ? null : req.defer();
	};
}

/* ── radios ──────────────────────────────────────────────────────────── */

/** Radios from netifd, with the interface iwinfo should be asked about (an AP first). */
function radios() {
	let st = null;

	try {
		st = bus().call('network.wireless', 'status', {});
	}
	catch (e) {
		st = null;
	}

	const out = [];

	for (let name, r in (type(st) == 'object' ? st : {})) {
		let ifname = null, ap = null;

		for (let i in r?.interfaces ?? []) {
			if (type(i?.ifname) != 'string')
				continue;

			ifname ??= i.ifname;

			if (i?.config?.mode == 'ap')
				ap ??= i.ifname;
		}

		push(out, {
			name,
			up: !!r?.up && !r?.disabled,
			band: r?.config?.band,
			htmode: r?.config?.htmode,
			country: r?.config?.country,
			ifname: ap ?? ifname,
		});
	}

	return sort(out, (a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
}

/** Radios named by args.radio (all when absent), or null after failing the request. */
function selected(ctx, args) {
	const r = args.radio;

	if (r != null && r != '' && (type(r) != 'string' || match(r, RADIO_NAME) == null)) {
		fail(ctx, 'invalid', 'radio must be a radio section name', { radio: 'bad-name' });
		return null;
	}

	const all = radios();

	if (r == null || r == '')
		return all;

	const one = filter(all, (x) => x.name == r);

	if (!length(one)) {
		fail(ctx, 'not-found', `radio ${r} not found`, { radio: 'not-found' });
		return null;
	}

	return one;
}

/* ── per-radio scan ──────────────────────────────────────────────────── */

/** What `scan` reports for one radio; `entry` is its cache entry (or null). */
function view(radio, info, entry, cached, skipped) {
	const now = time();
	const v = { radio: radio.name, cached };

	if (radio.band)
		v.band = radio.band;

	if (info) {
		v.channel = info.channel;
		v.width = info.width;

		if (info.country)
			v.country = info.country;
	}

	if (skipped)
		v.skipped = skipped;

	if (entry) {
		v.scanned_at = entry.at;
		v.age = W.age(entry, now);
		v.stale = !W.fresh(entry, now);
		v.results = entry.results;
	}
	else {
		v.results = [];
	}

	return v;
}

/** Scans (or reads the cache for) one radio; done(view, info). */
function scan_radio(ctx, radio, force, done) {
	let entry = load()[radio.name];

	if (!radio.up)
		return done(view(radio, null, entry, !!entry, 'down'), null);

	if (!radio.ifname)
		return done(view(radio, null, entry, !!entry, 'no-interface'), null);

	icall(ctx, 'info', { device: radio.ifname }, (rc, data) => {
		if (rc != UBUS_STATUS_OK || type(data) != 'object')
			return done(view(radio, null, entry, !!entry, 'no-info'), null);

		// Old configs have `hwmode` instead of `band`: take it from the operating frequency.
		if (!radio.band && type(data.frequency) == 'int')
			radio.band = data.frequency < 3000 ? '2g' : data.frequency > 5925 ? '6g' : '5g';

		const info = {
			channel: type(data.channel) == 'int' ? data.channel : null,
			width: W.width_of(data.htmode ?? radio.htmode),
			country: (type(data.country) == 'string' && data.country != '00') ? data.country : radio.country,
		};

		// Without the operating channel the DFS guard cannot decide: do not scan.
		if (info.channel == null)
			return done(view(radio, null, entry, !!entry, 'no-info'), null);

		// Another request may have finished a scan while this one waited for `info`.
		entry = load()[radio.name];

		const blocker = W.scan_blocker(radio.band, info.channel, info.width);

		if (blocker)
			return done(view(radio, info, entry, !!entry, blocker), info);

		if (W.decide(entry, time(), force) == 'cache')
			return done(view(radio, info, entry, true), info);

		const waiting = inflight[radio.name];
		const finish = (v) => done(v, info);

		if (waiting)
			return push(waiting, finish);

		inflight[radio.name] = [finish];

		icall(ctx, 'scan', { device: radio.ifname }, (rc2, data2) => {
			const list = inflight[radio.name] ?? [];
			let v;

			delete inflight[radio.name];

			if (rc2 != UBUS_STATUS_OK) {
				v = view(radio, info, entry, !!entry, 'scan-failed');
			}
			else {
				const c = load();
				const e = { at: time(), channel: info.channel, width: info.width, results: W.normalize(data2?.results, radio.band) };

				c[radio.name] = e;
				save(c);
				v = view(radio, info, e, false);
			}

			for (let f in list)
				f(v);
		});
	});
}

/** Runs scan_radio over the radios in order; done(views, infos). */
function scan_all(ctx, list, force, done, i, views, infos) {
	i ??= 0;
	views ??= [];
	infos ??= [];

	if (i >= length(list))
		return done(views, infos);

	scan_radio(ctx, list[i], force, (v, info) => {
		push(views, v);
		push(infos, info);
		scan_all(ctx, list, force, done, i + 1, views, infos);
	});
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_scan(ctx, args) {
	const list = selected(ctx, args);

	if (list == null)
		return;

	scan_all(ctx, list, !!args.force, (views) => respond(ctx, { radios: views }));
}

/** Scores one radio's (cached) results against its regulatory channel list; done(advice). */
function advise_radio(ctx, radio, v, info, done) {
	const out = { ...v };

	delete out.results;
	out.networks = length(v.results);

	if (!v.scanned_at || !info || type(info.channel) != 'int') {
		out.channels = [];
		return done(out);
	}

	icall(ctx, 'freqlist', { device: radio.ifname }, (rc, data) => {
		const allowed = (rc == UBUS_STATUS_OK ? W.allowed_channels(data?.results, radio.band) : null)
			?? W.default_channels(radio.band, info.country);

		const a = W.score({ band: radio.band, channel: info.channel, width: info.width }, v.results, allowed);

		out.action = a.action;
		out.reason = a.reason;
		out.recommended = a.recommended;
		out.channels = a.channels;
		done(out);
	});
}

function m_advise(ctx, args) {
	const list = selected(ctx, args);

	if (list == null)
		return;

	scan_all(ctx, list, !!args.force, (views, infos) => {
		const out = [];

		function next(i) {
			if (i >= length(list))
				return respond(ctx, { radios: out });

			advise_radio(ctx, list[i], views[i], infos[i], (a) => {
				push(out, a);
				next(i + 1);
			});
		}

		next(0);
	});
}

return {
	'orbo.wifi': {
		scan: { args: { radio: '', force: false }, call: handler(m_scan) },
		advise: { args: { radio: '', force: false }, call: handler(m_advise) },
	},
};
