// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the event recorder (#63): the event schema, hotplug and safe-apply events, logd
// line parsing, filters and the dashboard summary. No I/O and no native modules, so
// router/tests/unit/ can run it with a plain ucode build. The ring buffer that stores events in RAM
// is router/lib/orbo/eventlog.uc. Installed as /usr/share/ucode/orbo/events.uc ('orbo.events').
//
// An event:
//   { id, ts, type, severity, key, params, mac?, iface?, count? }
// `key` is an i18n key of ui/src/i18n/en.json (`events.*`), `params` its placeholders (strings and
// numbers only), `mac` the client it is about (lower case), `iface` the netifd interface.

'use strict';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function` declarations.

const TYPES = [
	'dhcp', 'wan-failover', 'firewall-block', 'apply', 'update', 'interface', 'device', 'system',
];

const SEVERITIES = ['info', 'success', 'warning', 'error'];

/** Longest stored line in bytes; params are dropped from a longer event. */
const MAX_LINE = 1024;

/** Longest string param, in characters. */
const MAX_PARAM = 120;

/** Most params per event. */
const MAX_PARAMS = 8;

/** `list` answers at most this many events (default DEFAULT_LIMIT). */
const MAX_LIMIT = 500;
const DEFAULT_LIMIT = 100;

/** Blocked attempts from the same source to the same port within this many seconds are one event. */
const FIREWALL_WINDOW = 600;

/** `summary` covers this many seconds by default. */
const SUMMARY_WINDOW = 86400;

/** Alerts the summary carries. */
const MAX_ALERTS = 3;

const KEY = /^events\.[a-z0-9-]+(\.[a-z0-9-]+)*$/;
const MAC = /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/;
const IFACE = /^[A-Za-z0-9_.@-]{1,32}$/;
const PARAM_NAME = /^[a-z][a-z0-9_]{0,23}$/;

/** Kernel devices that come and go on their own (`net` hotplug): not worth an event. */
const VIRTUAL_DEV = /^(lo|ifb|veth|teql|gre|gretap|erspan|ip6tnl|ip6gre|ip6_vti|ip_vti|sit|tunl|nlmon|dummy|mon\.|wlan[0-9]+-[0-9]+$)/;

function mac_of(v) {
	if (type(v) != 'string')
		return null;

	const m = lc(trim(v));

	return match(m, MAC) ? m : null;
}

/* ── one Internet unless dual WAN (#217) ─────────────────────────────── */

const UPLINKS = ['wan', 'wan2', 'wwan'];

/** Uplink an interface belongs to: `wan6` and `wan_6` → `wan`, `wwan` → `wwan`; else null. */
function uplink_of(iface) {
	if (type(iface) != 'string')
		return null;

	const base = replace(iface, /_?6$/, '');

	return base in UPLINKS ? base : null;
}

function is_wan(iface) {
	return uplink_of(iface) != null;
}

/** Same rules as ui/src/lib/uplinks.ts, on a `WanOverview` (orbo.wan `overview`). */
function online(u) {
	return !!u?.up && u.mwan3 != 'offline' && u.mwan3 != 'disabled';
}

function active_uplinks(ov) {
	return filter(ov?.uplinks ?? [], (u) => online(u) && u.mwan3 != 'standby');
}

/** Dual WAN: an mwan3 policy with at least two uplinks it tracks. */
function is_dual(ov) {
	return !!ov?.policy && length(filter(ov?.uplinks ?? [], (u) => u.mwan3 && u.mwan3 != 'disabled')) >= 2;
}

/** The uplinks the UI shows: all with dual WAN, else the one in use (`shownUplinks`). */
function shown_uplinks(ov) {
	const all = ov?.uplinks ?? [];

	if (is_dual(ov) || length(all) < 2)
		return all;

	const active = active_uplinks(ov);

	if (length(active))
		return [active[0]];

	for (let u in all)
		if (online(u))
			return [u];

	for (let u in all)
		if (u.mwan3 != 'disabled')
			return [u];

	return [all[0]];
}

/**
 * A "disconnected" event about `iface` is noise: outside dual WAN, its uplink is not in use (left
 * out of mwan3, or not the one shown) while another uplink carries the traffic. `ov` is the
 * overview right now; without one nothing is quiet.
 */
function quiet(iface, ov) {
	const id = uplink_of(iface);

	if (!id || type(ov?.uplinks) != 'array' || length(ov.uplinks) < 2 || is_dual(ov))
		return false;

	let u = null;

	for (let x in ov.uplinks)
		if (x?.interface == id)
			u = x;

	if (!u)
		return false;

	let used = false;

	for (let x in shown_uplinks(ov))
		if (x.interface == id)
			used = true;

	if (u.mwan3 != 'disabled' && used)
		return false;

	for (let x in active_uplinks(ov))
		if (x.interface != id)
			return true;

	return false;
}

/**
 * logd's mwan3 events under the single-Internet rule, with the overview now: outside dual WAN a
 * quiet uplink's `offline` is dropped, and the in-use one's says it lost the Internet (there is no
 * backup to switch to). Dual WAN (or no overview): unchanged.
 */
function for_uplinks(events, ov) {
	if (ov == null || is_dual(ov))
		return events;

	const out = [];

	for (let e in events ?? []) {
		if (e.key == 'events.wan.offline') {
			if (quiet(e.iface, ov))
				continue;

			e.key = 'events.wan.lost';
		}

		push(out, e);
	}

	return out;
}

function clean_params(p) {
	const out = {};
	let n = 0;

	for (let k, v in (type(p) == 'object' ? p : {})) {
		if (n >= MAX_PARAMS || !match(k, PARAM_NAME))
			continue;

		if (type(v) == 'int' || type(v) == 'double')
			out[k] = v;
		else if (type(v) == 'bool')
			out[k] = v ? 1 : 0;
		else if (type(v) == 'string')
			out[k] = substr(v, 0, MAX_PARAM);
		else
			continue;

		n++;
	}

	return out;
}

/**
 * Validated copy of an event (for storage or from `orbo-event record`), or null.
 * `id` is kept only when it is a string (the store assigns its own).
 */
function normalize(e) {
	if (type(e) != 'object' || !(e.type in TYPES) || type(e.key) != 'string' || !match(e.key, KEY))
		return null;

	const ts = type(e.ts) == 'int' && e.ts > 0 ? e.ts : null;

	if (ts == null)
		return null;

	const out = {
		ts,
		type: e.type,
		severity: e.severity in SEVERITIES ? e.severity : 'info',
		key: e.key,
		params: clean_params(e.params),
	};

	if (type(e.id) == 'string' && length(e.id) && length(e.id) <= 32)
		out.id = e.id;

	const mac = mac_of(e.mac);

	if (mac)
		out.mac = mac;

	if (type(e.iface) == 'string' && match(e.iface, IFACE))
		out.iface = e.iface;

	if (type(e.count) == 'int' && e.count > 1)
		out.count = e.count;

	return out;
}

/**
 * One JSON line (no newline), never longer than MAX_LINE; null for an invalid event.
 */
function encode(e) {
	const n = normalize(e);

	if (!n)
		return null;

	let line = sprintf('%J', n);

	if (length(line) >= MAX_LINE) {
		n.params = {};
		line = sprintf('%J', n);
	}

	return line;
}

/** Events of a stored segment, oldest first. Torn or foreign lines are skipped. */
function decode(text) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		if (!length(line) || substr(line, 0, 1) != '{')
			continue;

		let e = null;

		try {
			e = json(line);
		}
		catch (err) {
			continue;
		}

		const n = normalize(e);

		if (n && n.id)
			push(out, n);
	}

	return out;
}

function ev(ts, type_, severity, key, params, extra) {
	const e = { ts, type: type_, severity, key, params: params ?? {} };

	for (let k, v in extra ?? {})
		if (v != null)
			e[k] = v;

	return e;
}

/* ── hotplug (router/hotplug/*, via /usr/libexec/orbo-event) ───────────── */

/**
 * Event for one hotplug call, or null when it is not worth recording.
 * `subsystem` is the hotplug.d directory (iface, dhcp, net), `env` the script's environment, `ov`
 * the uplinks right now (orbo.wan `overview`, optional): an uplink that goes down while it is not
 * in use (outside dual WAN, another one carries the traffic) is not recorded (#217).
 */
function hotplug_event(subsystem, env, now, ov) {
	env ??= {};

	const action = env.ACTION;

	switch (subsystem) {
	case 'iface': {
		const iface = env.INTERFACE;

		if (type(iface) != 'string' || !match(iface, IFACE) || iface == 'loopback')
			return null;

		const p = { iface };

		if (type(env.DEVICE) == 'string' && length(env.DEVICE))
			p.device = env.DEVICE;

		switch (action) {
		case 'ifup':
			return ev(now, 'interface', is_wan(iface) ? 'success' : 'info', 'events.iface.up', p, { iface });

		case 'ifdown':
			if (quiet(iface, ov))
				return null;

			return ev(now, 'interface', is_wan(iface) ? 'warning' : 'info', 'events.iface.down', p, { iface });

		case 'ifup-failed':
			if (quiet(iface, ov))
				return null;

			return ev(now, 'interface', 'error', 'events.iface.failed', p, { iface });
		}

		// ifupdate fires on every lease renewal; mwan3's connected/disconnected come from logd.
		return null;
	}

	case 'dhcp': {
		// dnsmasq's dhcp-script: add = new lease, update = renewal or restart, remove = expired.
		if (action != 'add')
			return null;

		const mac = mac_of(env.MACADDR);

		if (!mac)
			return null;

		const p = { mac };

		if (type(env.IPADDR) == 'string' && length(env.IPADDR))
			p.ip = env.IPADDR;

		if (type(env.HOSTNAME) == 'string' && length(env.HOSTNAME))
			p.name = env.HOSTNAME;

		if (type(env.DNSMASQ_INTERFACE) == 'string' && length(env.DNSMASQ_INTERFACE))
			p.device = env.DNSMASQ_INTERFACE;

		return ev(now, 'dhcp', 'info', p.name ? 'events.dhcp.lease' : 'events.dhcp.lease-unnamed', p, { mac });
	}

	case 'net': {
		const dev = env.INTERFACE ?? env.DEVICENAME;

		if (type(dev) != 'string' || !match(dev, IFACE) || match(dev, VIRTUAL_DEV))
			return null;

		if (action == 'add')
			return ev(now, 'device', 'info', 'events.net.added', { device: dev });

		if (action == 'remove')
			return ev(now, 'device', 'info', 'events.net.removed', { device: dev });

		return null;
	}
	}

	return null;
}

/* ── safe apply (router/ucode/orbo-apply.uc) ─────────────────────────── */

const OUTCOME = {
	'kept': ['success', 'events.apply.kept'],
	'reverted': ['info', 'events.apply.reverted'],
	'rolled-back': ['warning', 'events.apply.rolled-back'],
	'failed': ['error', 'events.apply.failed'],
};

/**
 * The key of an apply event: `<base>.labels` naming what changed (`what`: "Internet, DNS"), else
 * `<base>.one` for a single change, else `<base>` ("4 changes").
 */
function apply_key(base, params, what) {
	if (length(what)) {
		params.what = join(', ', what);
		return `${base}.labels`;
	}

	return params.changes == 1 ? `${base}.one` : base;
}

/**
 * Events for a transition of the safe-apply state file (`prev` → `next`, as saved by
 * orbo-apply.uc): an apply that starts confirming, and the outcome (kept, reverted, rolled back,
 * failed) when `last` changes. Returns an array (often empty).
 */
function apply_events(prev, next, now) {
	const out = [];

	if (next?.state == 'confirming' && prev?.state != 'confirming') {
		const params = { changes: next.changes ?? 0, timeout: next.timeout ?? 0 };
		const what = [];

		for (let k, v in (next.labels?.[next.owner] ?? {}))
			if (type(v) == 'string' && length(v) && !(v in what) && length(what) < 5)
				push(what, v);

		push(out, ev(now, 'apply', 'info', apply_key('events.apply.started', params, what), params));
	}

	const l = next?.last, p = prev?.last;

	if (l && OUTCOME[l.outcome] && (l.at != p?.at || l.outcome != p?.outcome)) {
		const params = { changes: l.changes ?? 0 };

		if (l.reason != null)
			params.reason = `${l.reason}`;

		const key = apply_key(OUTCOME[l.outcome][1], params, type(l.labels) == 'array' ? l.labels : []);

		push(out, ev(type(l.at) == 'int' ? l.at : now, 'apply', OUTCOME[l.outcome][0], key, params));
	}

	return out;
}

/* ── logd (`log read`), parsed when the UI asks ──────────────────────── */

/** Seconds from a logd `time` (milliseconds in current logd, seconds in old ones). */
function log_ts(t) {
	if (type(t) != 'int' && type(t) != 'double')
		return null;

	return t > 100000000000 ? int(t / 1000) : int(t);
}

/**
 * One logd message → event or null. Recognised: firewall drops and rejects (fw4 zone logging,
 * `drop wan in: … SRC=… PROTO=… DPT=…`) and WAN failover (mwan3track
 * `Interface wan (eth1) is offline|online`).
 */
function parse_line(msg, ts) {
	if (type(msg) != 'string' || ts == null)
		return null;

	// Cheap prefilter: most of the log is none of these.
	if (index(msg, 'SRC=') < 0 && index(msg, 'mwan3track') < 0)
		return null;

	let m = match(msg, /(drop|reject|DROP|REJECT)[ _]([A-Za-z0-9_-]+)[ _](in|out|forward|input|output)[^:]*: .*SRC=([0-9A-Fa-f.:]+) .*PROTO=([A-Za-z0-9]+)/);

	if (m) {
		const p = { src: m[4], proto: lc(m[5]), zone: m[2], action: lc(m[1]) };
		const port = match(msg, /DPT=([0-9]+)/);

		if (port)
			p.port = +port[1];

		const e = ev(ts, 'firewall-block', 'warning', port ? 'events.firewall.blocked-one' : 'events.firewall.blocked-any-one', p);

		e.count = 1;
		return e;
	}

	m = match(msg, /mwan3track[^:]*: Interface ([A-Za-z0-9_.-]+) \(([^)]*)\) is (offline|online)/);

	if (m) {
		const p = { iface: m[1] };

		if (length(m[2]))
			p.device = m[2];

		return m[3] == 'offline'
			? ev(ts, 'wan-failover', 'warning', 'events.wan.offline', p, { iface: m[1] })
			: ev(ts, 'wan-failover', 'success', 'events.wan.online', p, { iface: m[1] });
	}

	return null;
}

/**
 * Events from logd's `log read` reply (`{ log: [{ msg, id, priority, source, time }] }`), oldest
 * first. Repeated firewall blocks (same source, port and protocol within FIREWALL_WINDOW) become
 * one event with `count` and `params.count`.
 */
function parse_log(reply) {
	const out = [], open_fw = {};
	let i = 0;

	for (let l in (type(reply?.log) == 'array' ? reply.log : [])) {
		i++;

		const ts = log_ts(l?.time);
		const e = parse_line(l?.msg, ts);

		if (!e)
			continue;

		e.id = type(l.id) == 'int' ? `l${l.id}` : `l${ts}-${i}`;

		if (e.type == 'firewall-block') {
			const k = `${e.params.src}|${e.params.port ?? ''}|${e.params.proto}`;
			const prev = open_fw[k];

			if (prev && e.ts - prev.ts <= FIREWALL_WINDOW) {
				prev.count++;
				prev.params.count = prev.count;
				prev.ts = e.ts;
				continue;
			}

			e.params.count = 1;
			open_fw[k] = e;
		}

		push(out, e);
	}

	for (let e in out) {
		if (e.type != 'firewall-block')
			continue;

		e.key = `events.firewall.${e.params.port != null ? 'blocked' : 'blocked-any'}${e.count == 1 ? '-one' : ''}`;

		if (e.count == 1)
			delete e.count;
	}

	return out;
}

/* ── list and summary ────────────────────────────────────────────────── */

/**
 * Validated `list` arguments: { types, client, since, limit } or { fields } with i18n reasons.
 * `type` may be a string or an array of strings.
 */
function query(args) {
	const f = {}, q = { types: null, client: null, since: null, limit: DEFAULT_LIMIT };

	args ??= {};

	if (args.type != null && args.type != '') {
		const list = type(args.type) == 'array' ? args.type : [args.type];

		if (!length(list))
			q.types = null;
		else {
			q.types = [];

			for (let i = 0; i < length(list); i++) {
				if (!(list[i] in TYPES))
					f[type(args.type) == 'array' ? `type.${i}` : 'type'] = 'bad-value';
				else
					push(q.types, list[i]);
			}
		}
	}

	if (args.client != null && args.client != '') {
		q.client = mac_of(args.client);

		if (!q.client)
			f.client = 'bad-value';
	}

	if (args.since != null && args.since != 0) {
		if (type(args.since) != 'int' || args.since < 0)
			f.since = 'bad-value';
		else
			q.since = args.since;
	}

	if (args.limit != null && args.limit != 0) {
		if (type(args.limit) != 'int' || args.limit < 1 || args.limit > MAX_LIMIT)
			f.limit = 'out-of-range';
		else
			q.limit = args.limit;
	}

	return length(f) ? { fields: f } : q;
}

function newest_first(a, b) {
	if (a.ts != b.ts)
		return b.ts - a.ts;

	return a.id < b.id ? 1 : (a.id > b.id ? -1 : 0);
}

/** Events about a client: `mac`, or a MAC in params. */
function about(e, mac) {
	return e.mac == mac || e.params?.mac == mac;
}

/** `{ events, more }`: the matching events, newest first, at most q.limit. */
function select(events, q) {
	const out = [];

	for (let e in events ?? []) {
		if (q.types && !(e.type in q.types))
			continue;

		if (q.client && !about(e, q.client))
			continue;

		if (q.since != null && e.ts < q.since)
			continue;

		push(out, e);
	}

	sort(out, newest_first);

	const more = length(out) > q.limit;

	return { events: more ? slice(out, 0, q.limit) : out, more };
}

/**
 * Worth showing on the dashboard: errors, warnings (a WAN that dropped, a rolled-back change) and
 * updates. Firewall blocks are counted in by_type instead: there are too many to alert on each.
 */
function is_alert(e) {
	if (e.type == 'firewall-block')
		return false;

	return e.severity == 'warning' || e.severity == 'error' || e.type == 'update';
}

/**
 * Dashboard summary over the events since `since`:
 * `{ since, total, by_type, by_severity, alerts }` (alerts: the newest MAX_ALERTS alert events).
 */
function summary(events, since) {
	const by_type = {}, by_severity = {}, recent = [];

	for (let e in events ?? []) {
		if (e.ts < since)
			continue;

		by_type[e.type] = (by_type[e.type] ?? 0) + 1;
		by_severity[e.severity] = (by_severity[e.severity] ?? 0) + 1;
		push(recent, e);
	}

	sort(recent, newest_first);

	return {
		since,
		total: length(recent),
		by_type,
		by_severity,
		alerts: slice(filter(recent, is_alert), 0, MAX_ALERTS),
	};
}

export {
	TYPES,
	SEVERITIES,
	MAX_LINE,
	MAX_LIMIT,
	DEFAULT_LIMIT,
	FIREWALL_WINDOW,
	SUMMARY_WINDOW,
	MAX_ALERTS,
	UPLINKS,
	uplink_of,
	is_dual,
	shown_uplinks,
	quiet,
	for_uplinks,
	normalize,
	encode,
	decode,
	hotplug_event,
	apply_events,
	log_ts,
	parse_line,
	parse_log,
	query,
	select,
	summary
};
