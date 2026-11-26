// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// apps (#78): pure logic for per-application traffic (`orbo.apps`, router/ucode/orbo-apps.uc, and the
// cron collector router/libexec/orbo-apps). netifyd (optional package, feature `netifyd`) classifies
// flows; with `export_json` and no sink it writes /var/run/netifyd/sink-request.json every
// `update_interval` seconds, each flow carrying the bytes of that interval only (netifyd resets the
// counters after each export). The collector adds those bytes per app and per device into a small
// RAM state. No file or process access here.
//
// Local only: the netifyd.conf written by conf_text() turns off everything in netifyd 4.4.7 that
// talks to the network (the cloud sink, signature updates from api.netify.ai, a TCP socket, plugins).

'use strict';

const CONF = '/etc/netifyd.conf';
const EXPORT = '/var/run/netifyd/sink-request.json';
const DIR = '/tmp/orbo/apps';
const SOCKET = '/var/run/netifyd/netifyd.sock';
const INTERVAL = 60;

/** Kept in the state: apps per day, devices per app (today only). Beyond: `other` / not detailed. */
const KEEP_APPS = 100;
const KEEP_DEVICES = 32;
/** In a status reply. */
const VIEW_APPS = 50;
const VIEW_DEVICES = 20;
/** Days in the history, today included. */
const KEEP_DAYS = 7;
/** An export bigger than this is skipped (a router with that many flows has other problems). */
const MAX_EXPORT = 8388608;

/** netifyd application ids (`netify.<name>`) → display name and category. */
const NAMES = {
	'youtube': ['YouTube', 'video'], 'netflix': ['Netflix', 'video'], 'disney-plus': ['Disney+', 'video'],
	'disneyplus': ['Disney+', 'video'], 'amazon-prime': ['Prime Video', 'video'], 'prime-video': ['Prime Video', 'video'],
	'hbo': ['HBO Max', 'video'], 'hulu': ['Hulu', 'video'], 'twitch': ['Twitch', 'video'], 'vimeo': ['Vimeo', 'video'],
	'apple-tv': ['Apple TV', 'video'], 'plex': ['Plex', 'video'],
	'spotify': ['Spotify', 'music'], 'apple-music': ['Apple Music', 'music'], 'deezer': ['Deezer', 'music'],
	'soundcloud': ['SoundCloud', 'music'], 'tidal': ['Tidal', 'music'],
	'zoom': ['Zoom', 'calls'], 'teams': ['Microsoft Teams', 'calls'], 'microsoft-teams': ['Microsoft Teams', 'calls'],
	'webex': ['Webex', 'calls'], 'skype': ['Skype', 'calls'], 'google-meet': ['Google Meet', 'calls'], 'facetime': ['FaceTime', 'calls'],
	'whatsapp': ['WhatsApp', 'messaging'], 'telegram': ['Telegram', 'messaging'], 'signal': ['Signal', 'messaging'],
	'messenger': ['Messenger', 'messaging'], 'imessage': ['iMessage', 'messaging'], 'discord': ['Discord', 'messaging'],
	'facebook': ['Facebook', 'social'], 'instagram': ['Instagram', 'social'], 'tiktok': ['TikTok', 'social'],
	'snapchat': ['Snapchat', 'social'], 'twitter': ['X (Twitter)', 'social'], 'reddit': ['Reddit', 'social'],
	'linkedin': ['LinkedIn', 'social'], 'pinterest': ['Pinterest', 'social'],
	'steam': ['Steam', 'gaming'], 'xbox': ['Xbox', 'gaming'], 'xbox-live': ['Xbox Live', 'gaming'],
	'playstation': ['PlayStation', 'gaming'], 'nintendo': ['Nintendo', 'gaming'], 'epic-games': ['Epic Games', 'gaming'],
	'roblox': ['Roblox', 'gaming'], 'minecraft': ['Minecraft', 'gaming'], 'battle-net': ['Battle.net', 'gaming'],
	'icloud': ['iCloud', 'cloud'], 'apple-icloud': ['iCloud', 'cloud'], 'dropbox': ['Dropbox', 'cloud'],
	'google-drive': ['Google Drive', 'cloud'], 'onedrive': ['OneDrive', 'cloud'], 'microsoft-onedrive': ['OneDrive', 'cloud'],
	'office365': ['Microsoft 365', 'cloud'], 'microsoft-365': ['Microsoft 365', 'cloud'],
	'apple': ['Apple', 'web'], 'google': ['Google', 'web'], 'amazon': ['Amazon', 'web'], 'microsoft': ['Microsoft', 'web'],
	'github': ['GitHub', 'web'], 'wikipedia': ['Wikipedia', 'web'], 'cloudflare': ['Cloudflare', 'web'],
	'akamai': ['Akamai', 'web'], 'windows-update': ['Windows Update', 'web'], 'apple-update': ['Apple updates', 'web'],
};

/* ── netifyd.conf ─────────────────────────────────────────────────────── */

/** Orbo's local-only /etc/netifyd.conf. */
function conf_text() {
	return join('\n', [
		'# Written by Orbo (orbo.apps setEnabled, #78). Turning per-app traffic on writes this file again.',
		'# Local only: no cloud sink, no signature updates from api.netify.ai, no TCP socket, no plugins.',
		'# netifyd writes its flows to /var/run/netifyd/sink-request.json every minute (RAM);',
		'# /usr/libexec/orbo-apps (cron) adds them up in /tmp/orbo/apps. Nothing leaves the router.',
		'',
		'[netifyd]',
		'enable_sink = no',
		'export_json = yes',
		`update_interval = ${INTERVAL}`,
		'ssl_verify = yes',
		'',
		'[netify_api]',
		'enable_updates = no',
		'url_api =',
		'',
		'[socket]',
		`listen_path[0] = ${SOCKET}`,
		'',
		'[protocols]',
		'all=include',
		'',
	]);
}

/** INI text (inih rules: `;`/`#` comments, `key = value`) → { section: { key: value } }. */
function parse_ini(text) {
	const out = {};
	let sec = '';

	for (let l in split(text ?? '', '\n')) {
		l = trim(l);

		if (l == '' || substr(l, 0, 1) == ';' || substr(l, 0, 1) == '#')
			continue;

		const s = match(l, /^\[([^\]]*)\]$/);

		if (s) {
			sec = trim(s[1]);
			out[sec] ??= {};
			continue;
		}

		const kv = match(l, /^([^=:]+)[=:](.*)$/);

		if (kv) {
			out[sec] ??= {};
			out[sec][trim(kv[1])] = trim(replace(kv[2], /[ \t]+;.*$/, ''));
		}
	}

	return out;
}

/** inih GetBoolean: true/yes/on/1, false/no/off/0, anything else → `def`. */
function ini_bool(v, def) {
	v = lc(v ?? '');

	if (index(['true', 'yes', 'on', '1'], v) >= 0)
		return true;

	if (index(['false', 'no', 'off', '0'], v) >= 0)
		return false;

	return def;
}

/**
 * True when a netifyd.conf keeps everything on the router: no sink (default off), signature
 * updates explicitly off (netifyd 4.4.7 turns them on by default), no TCP listen address, no plugins.
 */
function local_only(text) {
	if (text == null)
		return false;

	const c = parse_ini(text);

	if (ini_bool(c.netifyd?.enable_sink, false))
		return false;

	if (ini_bool(c.netify_api?.enable_updates, true))
		return false;

	for (let k, v in c.socket ?? {})
		if (match(k, /^listen_address/) && v != '')
			return false;

	for (let sec in ['plugin_services', 'plugin_tasks', 'plugin_detections', 'plugin_stats'])
		if (length(keys(c[sec] ?? {})))
			return false;

	return true;
}

/* ── names ────────────────────────────────────────────────────────────── */

/** netifyd's `detected_application_name` → an id: `netify.youtube`, or `unknown`. */
function app_id(name) {
	if (type(name) != 'string')
		return 'unknown';

	name = lc(trim(name));

	if (name == '' || name == 'unknown' || length(name) > 64 || !match(name, /^[a-z0-9][a-z0-9._+-]*$/))
		return 'unknown';

	return name;
}

/** `netify.youtube` → "YouTube"; `netify.some-app` → "Some App"; `unknown` → "Unknown". */
function app_name(id) {
	if (id == 'unknown')
		return 'Unknown';

	const short = replace(id, /^netify\./, '');

	if (NAMES[short])
		return NAMES[short][0];

	const words = filter(split(short, /[-_.]+/), (w) => w != '');

	return length(words) ? join(' ', map(words, (w) => uc(substr(w, 0, 1)) + substr(w, 1))) : id;
}

function app_category(id) {
	return NAMES[replace(id, /^netify\./, '')]?.[1];
}

/* ── the export ───────────────────────────────────────────────────────── */

function count(v) {
	return type(v) == 'int' && v > 0 ? v : (type(v) == 'double' && v > 0 ? int(v) : 0);
}

function valid_mac(m) {
	return type(m) == 'string' && !!match(m, /^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/) && m != '00:00:00:00:00:00';
}

/**
 * sink-request.json text → [{ app, mac, rx, tx }] (one per flow with bytes), or null when it is not
 * an export. rx = bytes the device received (other_bytes), tx = sent (local_bytes). Only traffic to
 * the internet (`other_type` "remote"); NAT duplicates are already left out by netifyd.
 */
function parse_export(text) {
	let doc;

	try {
		doc = json(text ?? '');
	}
	catch (e) {
		return null;
	}

	if (type(doc) != 'object')
		return null;

	const out = [];

	if (type(doc.flows) != 'object')
		return out;

	for (let ifname, list in doc.flows) {
		if (type(list) != 'array')
			continue;

		for (let f in list) {
			if (type(f) != 'object' || f.ip_nat === true)
				continue;

			if (f.other_type != null && f.other_type != 'remote')
				continue;

			const rx = count(f.other_bytes), tx = count(f.local_bytes);

			if (!rx && !tx)
				continue;

			push(out, {
				app: app_id(f.detected_application_name),
				mac: valid_mac(f.local_mac) ? uc(f.local_mac) : null,
				rx, tx,
			});
		}
	}

	return out;
}

/* ── the state (/tmp/orbo/apps/usage.json) ────────────────────────────── */

/**
 * { v, since, updated?, mtime?, day, today: { app: { rx, tx, devices: { MAC: [rx, tx] } } },
 *   days: [{ day, apps: { app: [rx, tx] } }] (older days, oldest first) }
 */
function fresh(now, day) {
	return { v: 1, since: now, day, today: {}, days: [] };
}

function check_state(s, now, day) {
	if (type(s) != 'object' || s.v != 1 || type(s.day) != 'string' || type(s.today) != 'object' || type(s.days) != 'array')
		return fresh(now, day);

	return s;
}

/** Local day key of `t`: `YYYY-MM-DD`. `lt` is localtime (passed in so tests can fix it). */
function day_key(t, lt) {
	const d = (lt ?? localtime)(t);

	return sprintf('%04d-%02d-%02d', d.year, d.mon, d.mday);
}

/** Local midnight before `t`. */
function midnight(t, lt, tl) {
	return (tl ?? timelocal)({ ...(lt ?? localtime)(t), hour: 0, min: 0, sec: 0 });
}

function totals(today) {
	const out = {};

	for (let id, a in today)
		out[id] = [a.rx, a.tx];

	return out;
}

/** Moves today into the history when the day changed; keeps KEEP_DAYS - 1 older days. */
function rollover(s, day, since) {
	if (s.day == day)
		return s;

	if (length(keys(s.today)))
		push(s.days, { day: s.day, apps: totals(s.today) });

	s.days = filter(s.days, (d) => d.day < day);

	if (length(s.days) > KEEP_DAYS - 1)
		s.days = slice(s.days, length(s.days) - (KEEP_DAYS - 1));

	s.day = day;
	s.today = {};
	s.since = since;

	return s;
}

/** Adds one export's flows to today. `mtime` is the export's, `now` the run's time. */
function ingest(s, flows, mtime, now) {
	for (let f in flows) {
		let id = f.app;

		if (s.today[id] == null && length(keys(s.today)) >= KEEP_APPS)
			id = 'other';

		const a = s.today[id] ??= { rx: 0, tx: 0, devices: {} };

		a.rx += f.rx;
		a.tx += f.tx;

		if (f.mac == null)
			continue;

		if (a.devices[f.mac] == null && length(keys(a.devices)) >= KEEP_DEVICES)
			continue;

		const d = a.devices[f.mac] ??= [0, 0];

		d[0] += f.rx;
		d[1] += f.tx;
	}

	s.mtime = mtime;
	s.updated = now;

	return s;
}

const by_total = (a, b) => (b.rx + b.tx) - (a.rx + a.tx) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);

function app_entry(id, rx, tx) {
	const out = { id, name: id == 'other' ? 'Other' : app_name(id), rx, tx };
	const cat = app_category(id);

	if (cat)
		out.category = cat;

	return out;
}

/** The usage part of a status reply: { since, updated, apps, days }. */
function view(s) {
	const apps = [];

	for (let id, a in s.today) {
		const e = app_entry(id, a.rx, a.tx);
		const devs = [];

		for (let mac, d in a.devices)
			push(devs, { mac, rx: d[0], tx: d[1] });

		e.devices = slice(sort(devs, (x, y) => (y.rx + y.tx) - (x.rx + x.tx) || (x.mac < y.mac ? -1 : 1)), 0, VIEW_DEVICES);
		push(apps, e);
	}

	const day_view = (day, list) => {
		const out = [];

		for (let id, v in list)
			push(out, { id, name: id == 'other' ? 'Other' : app_name(id), rx: v[0], tx: v[1] });

		return { day, apps: slice(sort(out, by_total), 0, VIEW_APPS) };
	};

	const days = map(s.days, (d) => day_view(d.day, d.apps));

	push(days, day_view(s.day, totals(s.today)));

	const out = {
		since: s.since,
		apps: slice(sort(apps, by_total), 0, VIEW_APPS),
		days: slice(days, length(days) > KEEP_DAYS ? length(days) - KEEP_DAYS : 0),
	};

	if (s.updated != null)
		out.updated = s.updated;

	return out;
}

/* ── service state ────────────────────────────────────────────────────── */

/** The first `config netifyd` section (`/etc/config/netifyd`) → its name, or null. */
function uci_section(sections) {
	for (let s in sections ?? [])
		if (s?.['.type'] == 'netifyd')
			return s['.name'];

	return null;
}

/** On: UCI `enabled '1'` and a boot link (/etc/rc.d/S??netifyd). The package's UCI says 1 out of the box. */
function service_enabled(uci_enabled, rcd) {
	if (uci_enabled != '1')
		return false;

	for (let n in rcd ?? [])
		if (match(n, /^S[0-9]+netifyd$/))
			return true;

	return false;
}

export {
	CONF, EXPORT, DIR, SOCKET, INTERVAL, KEEP_APPS, KEEP_DEVICES, VIEW_APPS, VIEW_DEVICES, KEEP_DAYS, MAX_EXPORT,
	conf_text, parse_ini, ini_bool, local_only, app_id, app_name, app_category, parse_export,
	fresh, check_state, day_key, midnight, rollover, ingest, view, uci_section, service_enabled
};
