// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of notifications (#253): the settings in /etc/config/orbo_notify (validated, the view
// the UI gets without secrets), what a hotplug or apply event means for notifications (new unknown
// device, Internet down and back, WAN failover, rolled-back change), quiet hours, the rate limit, the
// texts (English and French) and the command lines that send them (ntfy and Telegram with
// uclient-fetch, e-mail with msmtp). No I/O: router/lib/orbo/notifyq.uc does that.
// Installed as /usr/share/ucode/orbo/notify.uc ('orbo.notify').
//
// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function` declarations.

'use strict';

import * as P from 'orbo.parental';
import { labels_fit } from 'orbo.uciops';
import { sh_quote } from 'orbo.files';

/** What can be notified. `internet`: down and back up; `failover`: one uplink of two (dual WAN). */
const EVENTS = ['device-new', 'internet', 'failover', 'storage', 'temperature', 'update', 'rollback', /* data allowance (#363) */ 'allowance', /* cable health (#393) */ 'cable', /* scheduled speed tests (#397) */ 'speed'];

/**
 * The events a saved list knew about when it has no `events_known` (saved before #363): an event added
 * since is on until the user turns it off, instead of silently missing from their list.
 */
const FIRST_EVENTS = ['device-new', 'internet', 'failover', 'storage', 'update', 'rollback'];

const CHANNELS = ['ntfy', 'telegram', 'email'];

/** Options that are never sent back to the UI: only `<name>_set` says whether one is saved. */
const SECRETS = { ntfy: ['topic', 'token'], telegram: ['token'], email: ['password'] };

const LANGS = ['en', 'fr'];
const DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const SECURITY = ['starttls', 'tls', 'none'];

const DEFAULTS = {
	rate_limit: 10,
	storage_pct: 90,
	quiet_start: '22:00',
	quiet_end: '07:00',
	ntfy_server: 'https://ntfy.sh',
	email_port: 587,
	weekly_day: 'mon',
	weekly_time: '09:00',
};

/** Messages per hour (`rate_limit`). */
const RATE_MIN = 1, RATE_MAX = 60;
const STORAGE_MIN = 50, STORAGE_MAX = 99;

/** Queued notifications older than this are dropped unsent (seconds). */
const MAX_AGE = 86400;
const MAX_QUEUE = 50;
/** The weekly summary (#398) waits longer: it is sent once a week. */
const WEEKLY_MAX_AGE = 3 * 86400;

/** Longest message body sent (bytes): ntfy keeps 4096, Telegram 4096 characters. */
const MAX_BODY = 3500;

/** Seconds a single send may take (uclient-fetch -T, msmtp timeout). */
const TIMEOUT = 15;

/** Update check: once a day, first one an hour after boot. */
const UPDATE_EVERY = 86400, UPDATE_FIRST = 3600;

/** Storage notice clears this many points under the threshold (no flapping around it). */
const STORAGE_HYSTERESIS = 5;

const UPLINKS = ['wan', 'wan2', 'wwan'];

const RE = {
	topic: /^[A-Za-z0-9_-]+$/,
	ntfy_token: /^[A-Za-z0-9_.-]+$/,
	server: /^https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?(\/[A-Za-z0-9._~-]+)*\/?$/,
	tg_token: /^[0-9]{3,15}:[A-Za-z0-9_-]+$/,
	chat_id: /^(-?[0-9]{1,20}|@[A-Za-z][A-Za-z0-9_]{3,31})$/,
	host: /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/,
	email: /^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z][A-Za-z]+$/,
	hhmm: /^([01][0-9]|2[0-3]):[0-5][0-9]$/,
	mac: /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/,
};

/** Lengths are checked here, not in the patterns: see labels_fit in orbo.uciops (#403). */
const FITS = {
	topic: (v) => length(v) <= 64,
	ntfy_token: (v) => length(v) <= 128,
	tg_token: (v) => length(split(v, ':')[1]) >= 20 && length(split(v, ':')[1]) <= 64,
	host: (v) => labels_fit(v, 64),
	email: (v) => {
		const m = match(v, /^(.*)@(.*)\.([^.]*)$/);

		return length(m[1]) <= 64 && length(m[2]) <= 253 && length(m[3]) <= 63;
	},
};

/** `v` is a well-formed `kind` (a key of RE). */
function valid(kind, v) {
	return !!match(v, RE[kind]) && (!FITS[kind] || FITS[kind](v));
}

/* ── helpers ──────────────────────────────────────────────────────────── */

function str(v) {
	return type(v) == 'string' ? v : (v == null ? '' : `${v}`);
}

function on(v) {
	return v === true || v === 1 || v in ['1', 'true', 'on', 'yes'];
}

function int_in(v, lo, hi, dflt) {
	const n = type(v) == 'int' ? v : (type(v) == 'string' && match(v, /^[0-9]{1,6}$/) ? +v : null);

	return n != null && n >= lo && n <= hi ? n : dflt;
}

/** No line breaks, NUL or control characters (they would split a header or a config line). */
function clean_line(s) {
	return type(s) == 'string' && !match(s, /[[:cntrl:]]/);
}

function list(v) {
	return type(v) == 'array' ? v : (v == null || v == '' ? [] : [v]);
}

/** Percent-encoding of everything but unreserved characters (RFC 3986), byte by byte. */
function urlencode(s) {
	s = str(s);

	let out = '';

	for (let i = 0; i < length(s); i++) {
		const c = ord(s, i);

		if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c in [45, 46, 95, 126])
			out += chr(c);
		else
			out += sprintf('%%%02X', c);
	}

	return out;
}

/** The first `max` bytes of `s`, never cutting a UTF-8 character in two. */
function cut(s, max) {
	s = str(s);

	if (length(s) <= max)
		return s;

	let n = max;

	while (n > 0 && (ord(s, n) & 0xc0) == 0x80)
		n--;

	return substr(s, 0, n) + '…';
}

function minutes(hhmm) {
	const m = match(str(hhmm), RE.hhmm);

	return m ? int(substr(hhmm, 0, 2)) * 60 + int(substr(hhmm, 3, 2)) : null;
}

/** E-mail addresses in a comma or space separated list; null when one is not an address. */
function addresses(v) {
	const out = [];

	for (let a in split(str(v), /[ ,;]+/)) {
		if (a == '')
			continue;

		if (!valid('email', a))
			return null;

		push(out, a);
	}

	return out;
}

/* ── settings ─────────────────────────────────────────────────────────── */

function section(raw, name) {
	const s = raw?.[name];

	return type(s) == 'object' ? s : {};
}

/**
 * The settings from the UCI sections of `orbo_notify` (cursor get_all or `uci get` values), with
 * defaults; invalid values fall back to them. Secrets are included: never send this to the UI (view()).
 */
function config(raw) {
	const m = section(raw, 'main');
	const evs = list(m.events);
	const known = m.events_known == null ? FIRST_EVENTS : list(m.events_known);
	const events = {};

	for (let e in EVENTS)
		events[e] = m.events == null ? true : (e in evs || (!(e in known) && !('none' in evs)));

	const n = section(raw, 'ntfy'), t = section(raw, 'telegram'), e = section(raw, 'email');
	const server = rtrim(str(n.server) || DEFAULTS.ntfy_server, '/');

	return {
		enabled: on(m.enabled),
		lang: m.lang in LANGS ? m.lang : 'en',
		events,
		quiet: {
			enabled: on(m.quiet),
			start: minutes(m.quiet_start) != null ? m.quiet_start : DEFAULTS.quiet_start,
			end: minutes(m.quiet_end) != null ? m.quiet_end : DEFAULTS.quiet_end,
		},
		rate_limit: int_in(m.rate_limit, RATE_MIN, RATE_MAX, DEFAULTS.rate_limit),
		storage_pct: int_in(m.storage_pct, STORAGE_MIN, STORAGE_MAX, DEFAULTS.storage_pct),
		// weekly summary (#398): off by default
		weekly: {
			enabled: on(m.weekly),
			day: m.weekly_day in DAYS ? m.weekly_day : DEFAULTS.weekly_day,
			time: minutes(m.weekly_time) != null ? m.weekly_time : DEFAULTS.weekly_time,
		},
		channels: {
			ntfy: {
				enabled: on(n.enabled),
				server: match(server, RE.server) ? server : DEFAULTS.ntfy_server,
				topic: valid('topic', str(n.topic)) ? n.topic : '',
				token: valid('ntfy_token', str(n.token)) ? n.token : '',
			},
			telegram: {
				enabled: on(t.enabled),
				token: valid('tg_token', str(t.token)) ? t.token : '',
				chat_id: match(str(t.chat_id), RE.chat_id) ? t.chat_id : '',
			},
			email: {
				enabled: on(e.enabled),
				host: valid('host', str(e.host)) ? e.host : '',
				port: int_in(e.port, 1, 65535, DEFAULTS.email_port),
				security: e.security in SECURITY ? e.security : 'starttls',
				user: clean_line(e.user) && length(e.user) <= 128 ? e.user : '',
				password: clean_line(e.password) && length(e.password) <= 128 ? e.password : '',
				from: valid('email', str(e.from)) ? e.from : '',
				to: addresses(e.to) ? join(', ', addresses(e.to)) : '',
			},
		},
	};
}

/** The channel has every value it needs to send (enabled or not). */
function complete(cfg, id) {
	const c = cfg?.channels?.[id];

	switch (id) {
	case 'ntfy':
		return !!(c?.server && c?.topic);
	case 'telegram':
		return !!(c?.token && c?.chat_id);
	case 'email':
		return !!(c?.host && c?.from && c?.to);
	}

	return false;
}

/** Channels that send: enabled and complete (`email` also needs msmtp: `has_email`). */
function ready_channels(cfg, has_email) {
	return filter(CHANNELS, (id) => cfg?.channels?.[id]?.enabled && complete(cfg, id) && (id != 'email' || has_email));
}

/** Notifications are on, the event is chosen and at least one channel can send. */
function wants(cfg, event, has_email) {
	return !!cfg?.enabled && !!cfg.events?.[event] && length(ready_channels(cfg, has_email)) > 0;
}

/** The weekly summary (#398) is on and can be sent. */
function wants_weekly(cfg, has_email) {
	return !!cfg?.enabled && !!cfg.weekly?.enabled && length(ready_channels(cfg, has_email)) > 0;
}

/** A queued notification still to be sent at `now`: chosen, and not too old. */
function current(cfg, item, now) {
	if (type(item?.ts) != 'int')
		return false;

	return item.event == 'weekly' ? !!cfg.weekly?.enabled && now - item.ts <= WEEKLY_MAX_AGE
		: !!cfg.events[item.event] && now - item.ts <= MAX_AGE;
}

/**
 * What `orbo.notify get` answers: the settings without secrets (`<secret>_set` instead), whether
 * msmtp is installed (`installed` on email), and the delivery state (`queued`, `last`).
 */
function view(cfg, st) {
	const ch = {};

	for (let id in CHANNELS) {
		const c = { ...cfg.channels[id] };

		for (let s in SECRETS[id]) {
			c[`${s}_set`] = length(c[s]) > 0;
			delete c[s];
		}

		c.ready = complete(cfg, id);
		ch[id] = c;
	}

	ch.email.installed = !!st?.has_email;

	const out = {
		enabled: cfg.enabled,
		lang: cfg.lang,
		events: { ...cfg.events },
		quiet: { ...cfg.quiet },
		rate_limit: cfg.rate_limit,
		storage_pct: cfg.storage_pct,
		weekly: { ...cfg.weekly },
		channels: ch,
		queued: st?.queued ?? 0,
	};

	if (st?.last)
		out.last = st.last;

	return out;
}

/** One channel field of `set`: [value, error code or null]. `secret`: '' clears it. */
function check_field(id, key, v) {
	if (key == 'enabled')
		return type(v) == 'bool' ? [v ? '1' : '0', null] : [null, 'bad-value'];

	if (type(v) == 'int' && key == 'port')
		v = `${v}`;

	if (type(v) != 'string' || !clean_line(v))
		return [null, 'bad-value'];

	v = trim(v);

	const empty_ok = key in ['token', 'user', 'password'] || (id == 'ntfy' && key == 'topic') || (id == 'telegram' && key == 'chat_id')
		|| (id == 'email' && key in ['host', 'from', 'to']);

	if (v == '')
		return empty_ok ? ['', null] : [null, 'required'];

	switch (`${id}.${key}`) {
	case 'ntfy.server':
		v = rtrim(v, '/');
		return match(v, RE.server) && length(v) <= 200 ? [v, null] : [null, 'bad-value'];
	case 'ntfy.topic':
		return valid('topic', v) ? [v, null] : [null, 'bad-value'];
	case 'ntfy.token':
		return valid('ntfy_token', v) ? [v, null] : [null, 'bad-value'];
	case 'telegram.token':
		return valid('tg_token', v) ? [v, null] : [null, 'bad-value'];
	case 'telegram.chat_id':
		return match(v, RE.chat_id) ? [v, null] : [null, 'bad-value'];
	case 'email.host':
		return valid('host', v) && length(v) <= 253 ? [v, null] : [null, 'bad-value'];
	case 'email.port':
		return int_in(v, 1, 65535, null) != null ? [`${int_in(v, 1, 65535, null)}`, null] : [null, 'out-of-range'];
	case 'email.security':
		return v in SECURITY ? [v, null] : [null, 'bad-value'];
	case 'email.user':
		return length(v) <= 128 ? [v, null] : [null, 'too-long'];
	case 'email.password':
		return length(v) <= 128 ? [v, null] : [null, 'too-long'];
	case 'email.from':
		return valid('email', v) ? [v, null] : [null, 'bad-value'];
	case 'email.to': {
		const a = addresses(v);

		return a && length(a) && length(a) <= 5 ? [join(', ', a), null] : [null, a && length(a) > 5 ? 'too-many' : 'bad-value'];
	}
	}

	return [null, 'not-allowed'];
}

const CHANNEL_KEYS = {
	ntfy: ['enabled', 'server', 'topic', 'token'],
	telegram: ['enabled', 'token', 'chat_id'],
	email: ['enabled', 'host', 'port', 'security', 'user', 'password', 'from', 'to'],
};

/**
 * Validates `orbo.notify set` arguments against the saved settings `cfg` (with secrets). Every key is
 * optional; a secret that is absent keeps its saved value, '' clears it.
 * → { fields } (i18n codes keyed by argument path) or { sets: [[section, option, value|list]], cfg }
 * (`cfg`: the settings once saved). Turning a channel on needs its values (`<path>: "required"`).
 */
function check_set(cfg, a, has_email) {
	const f = {}, sets = [];
	const next = json(sprintf('%J', cfg));

	a ??= {};

	if (a.enabled != null) {
		if (type(a.enabled) != 'bool')
			f.enabled = 'bad-value';
		else {
			next.enabled = a.enabled;
			push(sets, ['main', 'enabled', a.enabled ? '1' : '0']);
		}
	}

	if (a.lang != null && a.lang != '') {
		if (!(a.lang in LANGS))
			f.lang = 'bad-value';
		else {
			next.lang = a.lang;
			push(sets, ['main', 'lang', a.lang]);
		}
	}

	if (a.events != null) {
		if (type(a.events) != 'object')
			f.events = 'bad-value';
		else {
			for (let k, v in a.events) {
				if (!(k in EVENTS))
					f[`events.${k}`] = 'not-allowed';
				else if (type(v) != 'bool')
					f[`events.${k}`] = 'bad-value';
				else
					next.events[k] = v;
			}

			push(sets, ['main', 'events', filter(EVENTS, (e) => next.events[e])]);
			push(sets, ['main', 'events_known', [...EVENTS]]);
		}
	}

	if (a.quiet != null) {
		if (type(a.quiet) != 'object')
			f.quiet = 'bad-value';
		else {
			if (a.quiet.enabled != null) {
				if (type(a.quiet.enabled) != 'bool')
					f['quiet.enabled'] = 'bad-value';
				else {
					next.quiet.enabled = a.quiet.enabled;
					push(sets, ['main', 'quiet', a.quiet.enabled ? '1' : '0']);
				}
			}

			for (let k in ['start', 'end'])
				if (a.quiet[k] != null) {
					if (minutes(a.quiet[k]) == null)
						f[`quiet.${k}`] = 'bad-value';
					else {
						next.quiet[k] = a.quiet[k];
						push(sets, ['main', `quiet_${k}`, a.quiet[k]]);
					}
				}

			if (next.quiet.enabled && next.quiet.start == next.quiet.end)
				f['quiet.end'] = 'bad-value';
		}
	}

	// weekly summary (#398)
	if (a.weekly != null) {
		if (type(a.weekly) != 'object')
			f.weekly = 'bad-value';
		else
			for (let k, v in a.weekly) {
				const good = { enabled: type(v) == 'bool', day: v in DAYS, time: type(v) == 'string' && minutes(v) != null }[k];

				if (!good) {
					f[`weekly.${k}`] = good == null ? 'not-allowed' : 'bad-value';
					continue;
				}

				next.weekly[k] = v;
				push(sets, ['main', k == 'enabled' ? 'weekly' : `weekly_${k}`, k == 'enabled' ? (v ? '1' : '0') : v]);
			}
	}

	for (let k in [['rate_limit', RATE_MIN, RATE_MAX], ['storage_pct', STORAGE_MIN, STORAGE_MAX]])
		if (a[k[0]] != null) {
			if (type(a[k[0]]) != 'int' || a[k[0]] < k[1] || a[k[0]] > k[2])
				f[k[0]] = 'out-of-range';
			else {
				next[k[0]] = a[k[0]];
				push(sets, ['main', k[0], `${a[k[0]]}`]);
			}
		}

	if (a.channels != null) {
		if (type(a.channels) != 'object')
			f.channels = 'bad-value';
		else
			for (let id, c in a.channels) {
				if (!(id in CHANNELS)) {
					f[`channels.${id}`] = 'not-allowed';
					continue;
				}

				if (type(c) != 'object') {
					f[`channels.${id}`] = 'bad-value';
					continue;
				}

				for (let k, v in c) {
					if (!(k in CHANNEL_KEYS[id])) {
						f[`channels.${id}.${k}`] = 'not-allowed';
						continue;
					}

					const r = check_field(id, k, v);

					if (r[1]) {
						f[`channels.${id}.${k}`] = r[1];
						continue;
					}

					next.channels[id][k] = k == 'enabled' ? r[0] == '1' : (k == 'port' ? +r[0] : r[0]);
					push(sets, [id, k, r[0]]);
				}
			}
	}

	// A channel that is on must be able to send.
	for (let id in CHANNELS) {
		const c = next.channels[id];

		if (!c.enabled || a.channels?.[id] == null)
			continue;

		const need = { ntfy: ['topic'], telegram: ['token', 'chat_id'], email: ['host', 'from', 'to'] }[id];

		for (let k in need)
			if (!length(str(c[k])) && f[`channels.${id}.${k}`] == null)
				f[`channels.${id}.${k}`] = 'required';

		if (id == 'email' && !has_email && a.channels.email.enabled === true)
			f['channels.email.enabled'] = 'not-found';
	}

	return length(f) ? { fields: f } : { sets, cfg: next };
}

/* ── time ─────────────────────────────────────────────────────────────── */

/** Local `HH:MM` at `ts` in the POSIX TZ `tz` (parsed by orbo.parental). */
function clock(tz, ts) {
	const l = P.local(tz ?? { std: 0 }, ts);

	return sprintf('%02d:%02d', l.hour, l.min);
}

/** Inside the quiet hours at `ts` (local time). A window whose end is not after its start crosses midnight. */
function in_quiet(cfg, tz, ts) {
	if (!cfg?.quiet?.enabled)
		return false;

	const s = minutes(cfg.quiet.start), e = minutes(cfg.quiet.end);

	if (s == null || e == null || s == e)
		return false;

	const l = P.local(tz ?? { std: 0 }, ts), x = l.hour * 60 + l.min;

	return s < e ? (x >= s && x < e) : (x >= s || x < e);
}

/** Send times of the last hour (`sent`, Unix s) leave room for another message. */
function rate_ok(sent, limit, now) {
	return length(filter(sent ?? [], (t) => now - t < 3600)) < limit;
}

/** Send times worth keeping (the last hour). */
function recent(sent, now) {
	return filter(sent ?? [], (t) => type(t) == 'int' && now - t < 3600);
}

/** Retry delay after `fails` failed sends in a row: 1, 2, 4, 8 then 15 minutes. */
function backoff(fails) {
	return min(60 * (1 << min(max(fails - 1, 0), 4)), 900);
}

/* ── hotplug and apply events → notifications ────────────────────────── */

function uplink_of(iface) {
	if (type(iface) != 'string')
		return null;

	const base = replace(iface, /_?6$/, '');

	return base in UPLINKS ? base : null;
}

const UP = ['ifup', 'connected'], DOWN = ['ifdown', 'ifup-failed', 'disconnected'];

/**
 * Internet down and back, WAN failover: `state.uplinks` ({ wan: 'up'|'down' }), `state.online`
 * (null until known) and `state.down_since` are updated in place; returns the notifications for
 * this change (often none). `dual`: dual WAN (mwan3 policy over two uplinks), where one uplink going
 * down while another carries the traffic is a failover; otherwise only the Internet as a whole counts.
 * IPv6 twins (`wan6`) are ignored: their IPv4 interface says the same.
 */
function uplink_change(state, iface, action, dual, now) {
	const id = uplink_of(iface);

	if (!id || iface != id)
		return [];

	const status = action in UP ? 'up' : (action in DOWN ? 'down' : null);

	if (!status)
		return [];

	state.uplinks ??= {};

	const prev = state.uplinks[id];

	if (prev == status)
		return [];

	state.uplinks[id] = status;

	const ups = sort(filter(keys(state.uplinks), (k) => state.uplinks[k] == 'up'));
	const was = state.online ?? true;
	const now_on = length(ups) > 0;
	const out = [];

	state.online = now_on;

	if (was && !now_on) {
		state.down_since = now;
		push(out, { event: 'internet', kind: 'down', ts: now, p: { iface: id } });
	}
	else if (!was && now_on) {
		const p = { iface: ups[0] };

		if (type(state.down_since) == 'int')
			p.since = state.down_since;

		delete state.down_since;
		push(out, { event: 'internet', kind: 'up', ts: now, p });
	}
	else if (now_on && dual && prev != null) {
		if (status == 'down')
			push(out, { event: 'failover', kind: 'down', ts: now, p: { iface: id, other: join(', ', filter(ups, (u) => u != id)) } });
		else
			push(out, { event: 'failover', kind: 'up', ts: now, p: { iface: id } });
	}

	return out;
}

/**
 * A dhcp hotplug call (dnsmasq's `add`: a new lease) of a device that is not known yet → the
 * `device-new` notification, else null. `known(mac)` tells whether it was seen before.
 */
function device_new(env, known, now) {
	if (env?.ACTION != 'add')
		return null;

	const mac = lc(trim(str(env.MACADDR)));

	if (!match(mac, RE.mac) || known(mac))
		return null;

	const p = { mac };

	if (clean_line(env.IPADDR) && length(env.IPADDR) <= 45)
		p.ip = env.IPADDR;

	if (clean_line(env.HOSTNAME) && length(env.HOSTNAME) && length(env.HOSTNAME) <= 63)
		p.name = env.HOSTNAME;

	return { event: 'device-new', kind: 'new', ts: now, p };
}

/** Rolled-back changes among the event recorder's apply events (router/lib/orbo/events.uc). */
function rollbacks(events) {
	const out = [];

	for (let e in events ?? [])
		if (type(e?.key) == 'string' && index(e.key, 'events.apply.rolled-back') == 0) {
			const p = { changes: e.params?.changes ?? 0 };

			if (e.params?.what)
				p.what = e.params.what;

			if (e.params?.reason)
				p.reason = e.params.reason;

			push(out, { event: 'rollback', kind: 'rolled-back', ts: e.ts, p });
		}

	return out;
}

/* ── texts ────────────────────────────────────────────────────────────── */

const TEXT = {
	en: {
		test: ['Test notification', 'Notifications from {host} work. You will get the events you chose in Orbo.'],
		'device-new': ['New device on the network', '{who} connected ({details}).'],
		'device-new.waiting': ['New device waiting for approval', '{who} connected ({details}). It has no Internet until you approve it in Orbo › Clients: {url}'],
		'internet.down': ['Internet is down', '{iface} lost the connection at {time}.'],
		'internet.up': ['Internet is back', 'The Internet works again since {time} ({iface}).'],
		'internet.up.since': ['Internet is back', 'The Internet was down for {duration}, from {since} to {time}.'],
		'failover.down': ['Switched to the backup Internet', '{iface} went down at {time}. Traffic now uses {other}.'],
		'failover.up': ['{iface} is back', '{iface} works again since {time}.'],
		storage: ['Router storage almost full', 'The flash is {pct}% full ({free} free). Remove packages you do not use in Orbo › Packages.'],
		temperature: ['The router is too hot', 'The sensor {sensor} reads {c} °C; its limit is {crit} °C. Give the router more air or move it to a cooler place.'],
		'update.orbo': ['Orbo update available', 'Orbo {version} is available. Install it from Orbo › Settings › About.'],
		'update.packages': ['Package updates available', '{count} package updates are available in Orbo › Packages.'],
		'update.both': ['Orbo update available', 'Orbo {version} and {count} other package updates are available.'],
		'allowance.warn': ['Data allowance: {pct}% used', '{iface} has used {used} of {limit}. The count starts again on {reset}.'],
		'allowance.full': ['Data allowance used up', '{iface} has used {used} of {limit}. The count starts again on {reset}.'],
		'allowance.cut': ['Data allowance used up', '{iface} has used {used} of {limit} and is being cut off until {reset}. To lift this: Orbo › Internet › Data allowance.'],
		'cable.slow': ['Slow cable on port {port}', 'Port {port} runs at {speed} Mbps instead of its usual {usual} Mbps. The cable or a plug is probably damaged: plug both ends in again, then try another cable.'],
		'cable.errors': ['Bad cable on port {port}', 'Port {port} keeps receiving damaged data ({count} errors in the last hour). Plug both ends of the cable in again, then try another cable.'],
		'cable.loop': ['Network loop', 'The device gets its own traffic back on port {port}. Two of its ports, or two of a switch, are probably joined by a cable: unplug the one that is not needed.'],
		speed: ['Internet slower than promised', '{iface}: the last {count} scheduled speed tests were clearly below the speed of your plan. Latest: {result}. Nothing on the router explains it: ask your provider.'],
		'speed.down': '{got} of {plan} Mbps down', 'speed.up': '{got} of {plan} Mbps up',
		rollback: ['A change was undone', '{what} was not kept in time, so the router went back to the previous settings at {time}.'],
		weekly: ['Weekly summary', '{body}'],	// #398, the text: router/lib/orbo/weekly.uc
		digest: ['{count} notifications', ''],
		unknown: 'An unknown device',
		vendor: 'A {vendor} device',
		change: 'The last change',
		h: '{h} h {m} min', m: '{m} min', s: '{s} s',
	},
	fr: {
		test: ['Notification de test', 'Les notifications de {host} fonctionnent. Vous recevrez les événements choisis dans Orbo.'],
		'device-new': ['Nouvel appareil sur le réseau', '{who} s’est connecté ({details}).'],
		'device-new.waiting': ['Nouvel appareil à approuver', '{who} s’est connecté ({details}). Il n’a pas Internet tant que vous ne l’approuvez pas dans Orbo › Clients : {url}'],
		'internet.down': ['Internet est coupé', '{iface} a perdu la connexion à {time}.'],
		'internet.up': ['Internet est revenu', 'Internet fonctionne de nouveau depuis {time} ({iface}).'],
		'internet.up.since': ['Internet est revenu', 'Internet a été coupé pendant {duration}, de {since} à {time}.'],
		'failover.down': ['Bascule sur l’accès de secours', '{iface} est tombé à {time}. Le trafic passe maintenant par {other}.'],
		'failover.up': ['{iface} est revenu', '{iface} fonctionne de nouveau depuis {time}.'],
		storage: ['Stockage du routeur presque plein', 'La mémoire flash est pleine à {pct} % ({free} libres). Supprimez les paquets inutiles dans Orbo › Paquets.'],
		temperature: ['Le routeur est trop chaud', 'Le capteur {sensor} indique {c} °C ; sa limite est de {crit} °C. Aérez le routeur ou placez-le dans un endroit plus frais.'],
		'update.orbo': ['Mise à jour d’Orbo disponible', 'Orbo {version} est disponible. Installez-la depuis Orbo › Réglages › À propos.'],
		'update.packages': ['Mises à jour disponibles', '{count} mises à jour de paquets sont disponibles dans Orbo › Paquets.'],
		'update.both': ['Mise à jour d’Orbo disponible', 'Orbo {version} et {count} autres mises à jour de paquets sont disponibles.'],
		'allowance.warn': ['Forfait de données : {pct} % utilisés', '{iface} a utilisé {used} sur {limit}. Le compteur repart de zéro le {reset}.'],
		'allowance.full': ['Forfait de données épuisé', '{iface} a utilisé {used} sur {limit}. Le compteur repart de zéro le {reset}.'],
		'allowance.cut': ['Forfait de données épuisé', '{iface} a utilisé {used} sur {limit} et va être coupé jusqu’au {reset}. Pour rétablir : Orbo › Internet › Forfait de données.'],
		'cable.slow': ['Câble lent sur le port {port}', 'Le port {port} fonctionne à {speed} Mbps au lieu de {usual} Mbps d’habitude. Le câble ou une prise est sans doute abîmé : rebranchez les deux bouts, puis essayez un autre câble.'],
		'cable.errors': ['Mauvais câble sur le port {port}', 'Le port {port} reçoit sans cesse des données abîmées ({count} erreurs dans la dernière heure). Rebranchez les deux bouts du câble, puis essayez un autre câble.'],
		'cable.loop': ['Boucle réseau', 'L’appareil reçoit son propre trafic sur le port {port}. Un câble relie sans doute deux de ses ports, ou deux ports d’un switch : débranchez celui qui est en trop.'],
		speed: ['Internet plus lent que promis', '{iface} : les {count} derniers tests de débit programmés sont nettement sous le débit de votre offre. Dernier test : {result}. Rien ne l’explique du côté du routeur : contactez votre opérateur.'],
		'speed.down': '{got} sur {plan} Mbit/s en réception', 'speed.up': '{got} sur {plan} Mbit/s en envoi',
		rollback: ['Une modification a été annulée', '{what} n’a pas été confirmé à temps : le routeur est revenu aux réglages précédents à {time}.'],
		weekly: ['Résumé de la semaine', '{body}'],
		digest: ['{count} notifications', ''],
		unknown: 'Un appareil inconnu',
		vendor: 'Un appareil {vendor}',
		change: 'La dernière modification',
		h: '{h} h {m} min', m: '{m} min', s: '{s} s',
	},
};

function fill(tpl, p) {
	return replace(tpl, /\{([a-z_]+)\}/g, (all, k) => p[k] != null ? `${p[k]}` : all);
}

function duration(lang, secs) {
	const T = TEXT[lang] ?? TEXT.en;

	secs = max(int(secs), 0);

	if (secs >= 3600)
		return fill(T.h, { h: int(secs / 3600), m: int(secs % 3600 / 60) });

	if (secs >= 60)
		return fill(T.m, { m: int(secs / 60) });

	return fill(T.s, { s: secs });
}

function size(bytes) {
	if (bytes >= 1048576)
		return sprintf('%.1f MB', bytes / 1048576.0);

	return sprintf('%d KB', int(bytes / 1024));
}

/** Decimal gigabytes, as operators count them (#363). */
function gigabytes(bytes, lang) {
	return sprintf(lang == 'fr' ? '%.1f Go' : '%.1f GB', bytes / 1000000000.0);
}

/** Local date at `ts`, YYYY-MM-DD (French: DD/MM/YYYY). */
function date(tz, ts, lang) {
	const l = P.local(tz ?? { std: 0 }, ts);

	return lang == 'fr' ? sprintf('%02d/%02d/%d', l.mday, l.mon, l.year) : sprintf('%d-%02d-%02d', l.year, l.mon, l.mday);
}

/**
 * One notification as text: { title, body, priority (1–5, ntfy's scale), tags (ntfy emoji names) }.
 * `ctx`: { lang, host, tz, vendor(mac), ui (Orbo's address on the LAN, with its last slash) }.
 */
function compose(item, ctx) {
	const T = TEXT[ctx?.lang] ?? TEXT.en;
	const p = { ...(item?.p ?? {}), time: clock(ctx?.tz, item?.ts ?? 0), host: ctx?.host ?? 'Orbo' };
	let key = item?.event, prio = 3, tags = 'information_source';

	switch (item?.event) {
	case 'test':
		tags = 'white_check_mark';
		break;

	case 'device-new': {
		const v = ctx?.vendor ? ctx.vendor(p.mac) : null;

		p.who = p.name ?? (v ? fill(T.vendor, { vendor: v }) : T.unknown);
		p.details = join(', ', filter([p.ip, p.mac], (x) => x != null));
		tags = 'bust_in_silhouette';

		// device approval (#358): the link opens the device's page, where Approve is.
		if (p.waiting) {
			key = 'device-new.waiting';
			prio = 4;
			p.url = `${ctx?.ui ?? 'http://192.168.1.1:8888/'}#/clients/${uc(p.mac)}`;
		}
		break;
	}

	case 'internet':
		if (item.kind == 'down') {
			key = 'internet.down';
			prio = 4;
			tags = 'warning';
		}
		else {
			key = p.since != null ? 'internet.up.since' : 'internet.up';
			tags = 'white_check_mark';

			if (p.since != null) {
				p.duration = duration(ctx?.lang, item.ts - p.since);
				p.since = clock(ctx?.tz, p.since);
			}
		}
		break;

	case 'failover':
		key = item.kind == 'down' ? 'failover.down' : 'failover.up';
		prio = item.kind == 'down' ? 4 : 3;
		tags = item.kind == 'down' ? 'warning' : 'white_check_mark';
		break;

	case 'storage':
		p.free = size(p.free ?? 0);
		prio = 4;
		tags = 'floppy_disk';
		break;

	case 'temperature':
		prio = 5;
		tags = 'thermometer';
		break;

	case 'update':
		key = p.version && p.count ? 'update.both' : (p.version ? 'update.orbo' : 'update.packages');
		tags = 'arrow_up';
		break;

	case 'allowance':
		key = item.kind == 'warn' ? 'allowance.warn' : (p.cut ? 'allowance.cut' : 'allowance.full');
		p.pct = p.limit ? int(p.used * 100 / p.limit) : 0;
		p.used = gigabytes(p.used ?? 0, ctx?.lang);
		p.limit = gigabytes(p.limit ?? 0, ctx?.lang);
		p.reset = date(ctx?.tz, p.reset ?? 0, ctx?.lang);
		prio = 4;
		tags = 'bar_chart';
		break;

	case 'cable':	// cable health (#393)
		key = `cable.${item.kind}`;

		if (!T[key])
			return null;

		prio = item.kind == 'loop' ? 5 : 4;
		tags = 'electric_plug';
		break;

	// scheduled speed tests (#397): only the directions that are low.
	case 'speed':
		p.result = join(', ', map(filter(['down', 'up'], (d) => p[d] != null),
			(d) => fill(T[`speed.${d}`], { got: p[d], plan: p[`plan_${d}`] })));
		prio = 3;
		tags = 'snail';
		break;

	case 'weekly':
		tags = 'calendar';
		break;

	case 'rollback':
		p.what ??= T.change;
		prio = 4;
		tags = 'leftwards_arrow_with_hook';
		break;

	default:
		return null;
	}

	const t = T[key];

	return { title: fill(t[0], p), body: fill(t[1], p), priority: prio, tags };
}

/**
 * The message for the queued notifications: one as is, several as a digest (one line each, oldest
 * first, with their time), at most MAX_BODY bytes. Titles carry the router's name.
 */
function message(items, ctx) {
	const msgs = [];

	for (let it in items ?? []) {
		const m = compose(it, ctx);

		if (m)
			push(msgs, [it, m]);
	}

	if (!length(msgs))
		return null;

	const host = ctx?.host ?? 'Orbo';

	if (length(msgs) == 1) {
		const m = msgs[0][1];

		return { ...m, title: `${host}: ${m.title}`, body: cut(m.body, MAX_BODY) };
	}

	const T = TEXT[ctx?.lang] ?? TEXT.en;
	const lines = map(msgs, (x) => `${clock(ctx?.tz, x[0].ts)} ${x[1].title}: ${x[1].body}`);

	return {
		title: `${host}: ${fill(T.digest[0], { count: length(msgs) })}`,
		body: cut(join('\n', lines), MAX_BODY),
		priority: max(...map(msgs, (x) => x[1].priority)),
		tags: 'bell',
	};
}

/* ── sending ──────────────────────────────────────────────────────────── */

/** A msmtp config value in double quotes (msmtp unescapes \" and \\). */
function rc_quote(s) {
	return '"' + replace(replace(str(s), '\\', '\\\\'), '"', '\\"') + '"';
}

/** msmtp's configuration for the e-mail channel (written 0600: it holds the password). */
function msmtprc(c) {
	const lines = [
		'account orbo',
		`host ${c.host}`,
		`port ${c.port}`,
		`from ${c.from}`,
		`timeout ${TIMEOUT}`,
		`tls ${c.security == 'none' ? 'off' : 'on'}`,
		`tls_starttls ${c.security == 'starttls' ? 'on' : 'off'}`,
		'tls_trust_file /etc/ssl/certs/ca-certificates.crt',
		'syslog off',
	];

	if (length(c.user)) {
		push(lines, 'auth on', `user ${rc_quote(c.user)}`, `password ${rc_quote(c.password)}`);
	}
	else
		push(lines, 'auth off');

	push(lines, 'account default : orbo');

	return join('\n', lines) + '\n';
}

/** RFC 2047 encoded-word when the text is not plain ASCII. */
function header_text(s) {
	return match(s, /^[\x20-\x7e]*$/) ? s : `=?UTF-8?B?${b64enc(s)}?=`;
}

function mail(c, msg) {
	return join('\r\n', [
		`From: Orbo <${c.from}>`,
		`To: ${c.to}`,
		`Subject: ${header_text(msg.title)}`,
		'MIME-Version: 1.0',
		'Content-Type: text/plain; charset=UTF-8',
		'Content-Transfer-Encoding: 8bit',
		'Auto-Submitted: auto-generated',
		'',
		replace(msg.body, /\r?\n/g, '\r\n'),
		'',
	]);
}

/**
 * The command that sends `msg` through `id` (shell-quoted, stderr and stdout merged for classify()).
 * `body`: a 0600 file the caller writes `req.body` to first. → { cmd, body (text for that file) }.
 * Secrets go on uclient-fetch's command line (Telegram's token is part of its URL): /proc/<pid>/cmdline
 * shows them to local processes while it runs (a few seconds).
 */
function request(cfg, id, msg, files) {
	const c = cfg.channels[id];

	switch (id) {
	case 'ntfy': {
		const q = `title=${urlencode(msg.title)}&priority=${msg.priority ?? 3}&tags=${urlencode(msg.tags ?? '')}`;
		const auth = length(c.token) ? ` ${sh_quote(`--header=Authorization: Bearer ${c.token}`)}` : '';

		return {
			body: msg.body,
			cmd: `/bin/uclient-fetch -T ${TIMEOUT} -O /dev/null --post-file=${sh_quote(files.body)}${auth} ${sh_quote(`${c.server}/${c.topic}?${q}`)} 2>&1`,
		};
	}

	case 'telegram':
		return {
			body: `chat_id=${urlencode(c.chat_id)}&disable_web_page_preview=true&text=${urlencode(`${msg.title}\n\n${msg.body}`)}`,
			cmd: `/bin/uclient-fetch -T ${TIMEOUT} -O /dev/null --post-file=${sh_quote(files.body)} ${sh_quote(`https://api.telegram.org/bot${c.token}/sendMessage`)} 2>&1`,
		};

	case 'email':
		return {
			body: mail(c, msg),
			cmd: `/usr/bin/msmtp -C ${sh_quote(files.rc)} -t < ${sh_quote(files.body)} 2>&1`,
		};
	}

	return null;
}

/**
 * Why a send failed, from the command's exit status and output: `auth` (401/403, msmtp 77),
 * `not-found` (404: wrong topic path or server), `rate-limited` (429), `network` (no connection,
 * DNS), `tls` (certificate), `rejected` (any other refusal), `missing` (127: no such program).
 */
function classify(id, rc, out) {
	out = str(out);

	if (rc == 127)
		return 'missing';

	const http = match(out, /HTTP error ([0-9]{3})/);

	if (http) {
		const code = +http[1];

		return code in [401, 403] ? 'auth' : code == 404 ? 'not-found' : code == 429 ? 'rate-limited' : 'rejected';
	}

	if (id == 'email') {
		if (rc == 77 || match(out, /authenticat/i))
			return 'auth';

		if (match(out, /TLS|certificate/))
			return 'tls';

		if (rc in [68, 69, 75] || match(out, /cannot (connect|locate)|network|timed? ?out/i))
			return 'network';

		return 'rejected';
	}

	if (rc == 5 || match(out, /SSL|certificate/))
		return 'tls';

	if (rc == 4 || match(out, /Connection|resolve|timed out/i))
		return 'network';

	return 'rejected';
}

export {
	EVENTS, CHANNELS, SECRETS, LANGS, DAYS, SECURITY, DEFAULTS, MAX_AGE, MAX_QUEUE, MAX_BODY, TIMEOUT,
	WEEKLY_MAX_AGE, UPDATE_EVERY, UPDATE_FIRST, STORAGE_HYSTERESIS,
	urlencode, cut, addresses,
	config, complete, ready_channels, wants, wants_weekly, current, view, check_set,
	clock, in_quiet, rate_ok, recent, backoff,
	uplink_of, uplink_change, device_new, rollbacks,
	fill, duration, compose, message,
	request, msmtprc, mail, classify
};
