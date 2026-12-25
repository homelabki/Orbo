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
import * as Q from 'orbo.wifiquality'; // Wi-Fi quality per device (#355)
import { radio_of } from 'orbo.chanplan'; // channel plan (#356)
import { norm_mac } from 'orbo.clients';
import * as R from 'orbo.rpc';

const STATE_DIR = getenv('ORBO_STATE_DIR') ?? '/var/run/orbo';
const CACHE_FILE = `${STATE_DIR}/wifi-scan.json`;

const RADIO_NAME = /^[A-Za-z0-9_]{1,32}$/;

const respond = R.respond, fail = R.fail;
const guard = R.attempt('orbo.wifi'), handler = R.deferred('orbo.wifi');
const C = R.caller(connect, 30, guard), bus = C.bus;
/** Asynchronous call to rpcd's `iwinfo` object; cb(rc, data) runs exactly once. */
const icall = (ctx, method, args, cb) => C.acall(ctx, 'iwinfo', method, args, cb);

/** Scans in flight, per radio: callbacks waiting for the same scan (two tabs never scan twice). */
const inflight = {};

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
		const ifnames = [], modes = []; // channel plan (#356)

		for (let i in r?.interfaces ?? []) {
			if (type(i?.ifname) != 'string')
				continue;

			ifname ??= i.ifname;
			push(ifnames, i.ifname);
			push(modes, i?.config?.mode ?? 'ap');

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
			ifnames,
			modes,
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

/** Scans (or reads the cache for) one radio; done(view, info). `force` null (#356): never scans, only the cache. */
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
			raw: data, // channel plan (#356)
		};

		// Without the operating channel the DFS guard cannot decide: do not scan.
		if (info.channel == null)
			return done(view(radio, null, entry, !!entry, 'no-info'), null);

		// Another request may have finished a scan while this one waited for `info`.
		entry = load()[radio.name];

		const blocker = W.scan_blocker(radio.band, info.channel, info.width);

		if (blocker)
			return done(view(radio, info, entry, !!entry, blocker), info);

		if (force == null || W.decide(entry, time(), force) == 'cache')
			return done(view(radio, info, entry, !!entry), info);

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

/**
 * quality (#355): the last 24 hours the cron sampler kept in RAM: every device, or one (`mac`) with its
 * points and moves (`device: null` when it was not seen on this router's Wi-Fi).
 */
function m_quality(ctx, args) {
	const mac = length(args.mac ?? '') ? norm_mac(args.mac) : null;

	if (length(args.mac ?? '') && !mac)
		return fail(ctx, 'invalid', 'mac must be a MAC address', { mac: 'bad-value' });

	let ring = null;

	try {
		ring = json(readfile(`${getenv('ORBO_WIFIQUALITY_DIR') ?? Q.DIR}/ring.json`) ?? 'null');
	}
	catch (e) {
		ring = null;
	}

	const now = time();

	respond(ctx, { now, step: Q.STEP, [mac ? 'device' : 'devices']: Q.answer(Q.ring_check(ring), mac, now) });
}

/**
 * survey (#356): this router's radios for the channel plan (orbo.chanplan radio_of): what they do, what the
 * driver lists, and who is around. `scan`: looks around first, like `scan` with `force`; else from the cache.
 * For root (orbo.wifisync and its job): not in the ACL.
 */
function m_survey(ctx, args) {
	const list = radios();

	scan_all(ctx, list, args.scan ? true : null, (views, infos) => {
		const cache = load(), out = [];

		function next(i) {
			if (i >= length(list))
				return respond(ctx, { radios: out });

			const r = list[i], info = infos[i], entry = cache[r.name];

			if (!info)
				return next(i + 1);

			icall(ctx, 'freqlist', { device: r.ifname }, (rc, freq) => {
				icall(ctx, 'txpowerlist', { device: r.ifname }, (rc2, power) => {
					const bssids = [info.raw.bssid], others = filter(r.ifnames, (n) => n != r.ifname);

					function bssid(k) {
						if (k < length(others))
							return icall(ctx, 'info', { device: others[k] }, (rc3, d) => {
								push(bssids, d?.bssid);
								bssid(k + 1);
							});

						const v = radio_of(r, info.raw, { freq: freq?.results, power: power?.results }, bssids, entry, W.age(entry, time()));

						if (v)
							push(out, v);

						next(i + 1);
					}

					bssid(0);
				});
			});
		}

		next(0);
	});
}

return {
	'orbo.wifi': {
		scan: { args: { radio: '', force: false }, call: handler(m_scan) },
		advise: { args: { radio: '', force: false }, call: handler(m_advise) },
		quality: { args: { mac: '' }, call: handler(m_quality) }, // #355
		survey: { args: { scan: false }, call: handler(m_survey) }, // #356
	},
};
