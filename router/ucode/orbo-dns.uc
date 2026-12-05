// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.dns`, DNS-over-HTTPS and blocklists (#56, docs/api.md).
//
// Reads: UCI (`dhcp`, `orbo`, `https-dns-proxy`, committed + the caller's staged changes), what the
// cron job (/usr/libexec/orbo-dns) keeps in RAM under /tmp/orbo/dns, and two cheap ubus calls
// (`dnsmasq metrics`, procd `service list`). Writes never touch UCI directly: they stage through
// `orbo.apply stage` (label "DNS"), so every change goes through safe apply. Downloads happen in the
// cron job, never here; `update` only queues one.
//
// rpcd serves `uci` and `orbo.apply` from this same process, so both are called asynchronously
// (conn.defer) and methods reply later through req.reply().

'use strict';

import { readfile, writefile, mkdir, access, stat, chmod } from 'fs';
import { connect } from 'ubus';
import * as D from 'orbo.dns';
import * as U from 'orbo.uciops';

const DIR = getenv('ORBO_DNS_DIR') ?? D.DIR;
const CRONTAB = getenv('ORBO_CRONTAB') ?? '/etc/crontabs/root';
const DOH_INIT = '/etc/init.d/https-dns-proxy';
const CONFIGS = ['dhcp', 'orbo', 'https-dns-proxy'];

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'timeout': UBUS_STATUS_TIMEOUT,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (same shape as orbo-ports.uc) ───────────────────── */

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

function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		warn(`orbo.dns: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
		fail(ctx, 'unknown', `${e}`);
	}
}

/** Asynchronous call to an rpcd object; cb(rc, data) runs exactly once. */
function acall(ctx, object, method, args, cb) {
	let called = false;

	const once = (rc, data) => {
		if (called)
			return;

		called = true;
		guard(ctx, () => cb(rc, data));
	};

	let d = null;

	try {
		d = bus().defer(object, method, args, once);
	}
	catch (e) {
		d = null;
	}

	if (!d && !called) {
		conn = null;
		once(UBUS_STATUS_CONNECTION_FAILED, null);
	}
}

/** `uci get` of several configs for the caller's session (committed + staged): done({ config: values }). */
function configs(ctx, names, done, i, out) {
	i ??= 0;
	out ??= {};

	if (i >= length(names))
		return done(out);

	const args = { config: names[i] };

	if (ctx.sid)
		args.ubus_rpc_session = ctx.sid;

	acall(ctx, 'uci', 'get', args, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', `uci get ${names[i]} denied`);

		// A config that does not exist (no https-dns-proxy yet) reads as empty.
		out[names[i]] = rc == UBUS_STATUS_OK ? (data?.values ?? {}) : {};
		configs(ctx, names, done, i + 1, out);
	});
}

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		guard(ctx, () => fn(ctx, req.args ?? {}));

		return ctx.done ? null : req.defer();
	};
}

/** Replies with orbo.apply's answer (ApplyStatus, or its error body and status). */
function relay(ctx, method, args) {
	acall(ctx, 'orbo.apply', method, { ...args, ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_OK)
			return respond(ctx, data);

		if (data?.error)
			return respond(ctx, data, rc);

		fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
	});
}

/** Stages ops built from the caller's view of the configs; an empty change set stages nothing. */
function stage(ctx, build) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	configs(ctx, CONFIGS, (cfg) => {
		const r = build(cfg);

		if (r[1])
			return fail(ctx, 'invalid', 'invalid DNS settings, nothing was staged', r[1]);

		if (!length(r[0]))
			return relay(ctx, 'status', {});

		relay(ctx, 'stage', { ops: r[0], label: D.LABEL });
	});
}

/* ── observations (files and two cheap ubus calls) ────────────────────── */

function load(name) {
	try {
		return json(readfile(`${DIR}/${name}.json`) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function metrics_total() {
	try {
		return D.metrics_total(bus().call('dnsmasq', 'metrics'));
	}
	catch (e) {
		return null;
	}
}

function doh_running() {
	try {
		const r = bus().call('service', 'list', { name: 'https-dns-proxy' });

		for (let name, inst in r?.['https-dns-proxy']?.instances ?? {})
			if (inst?.running)
				return true;
	}
	catch (e) {
		// procd unreachable: not running as far as we know
	}

	return false;
}

function busy(name, stale) {
	const s = stat(`${DIR}/${name}`);

	return !!s && time() - s.mtime < stale;
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_status(ctx) {
	configs(ctx, CONFIGS, (cfg) => {
		const now = time();
		const sec = D.main_dnsmasq(cfg.dhcp);
		const set = D.settings(cfg.orbo?.dns);
		const metas = load('lists') ?? {};
		const st = load('state') ?? {};
		const groups = D.groups_of(cfg.orbo);
		const in_group = {};
		let last = null;

		for (let g in groups)
			for (let id in g.lists)
				in_group[id] = true;

		const lists = map(D.lists_of(cfg.orbo), (l) => {
			const m = metas[l.id]?.url == l.url ? metas[l.id] : null;
			const out = { ...l, domains: m?.domains ?? 0 };

			if (!(set.filtering && l.enabled) && !in_group[l.id])
				out.status = 'off';
			else
				out.status = m?.status ?? 'pending';

			if (m?.updated_at != null) {
				out.updated_at = m.updated_at;
				last = max(last ?? 0, m.updated_at);
			}

			if (m?.checked_at != null)
				out.checked_at = m.checked_at;

			if (m?.error)
				out.error = m.error;

			if (m?.capped)
				out.capped = true;

			return out;
		});

		const up = D.upstream_of(sec, cfg['https-dns-proxy']);
		const out = {
			filtering: set.filtering,
			schedule: set.schedule,
			update_at: set.update_at,
			lists,
			allow: set.allow,
			groups: map(groups, (g) => ({ ...g, domains: st.groups?.[g.tag]?.domains ?? 0 })),
			domains: st.main?.domains ?? 0,
			capped: !!st.main?.capped,
			max_domains: set.max_domains,
			query_log: D.query_log_active(sec),
			rebind_protection: U.opt(sec, 'rebind_protection') != '0',
			upstream: { ...up, doh_available: !!access(DOH_INIT), doh_running: doh_running() },
			stats: D.stats_view(load('stats'), metrics_total(), now),
			updating: busy('ulock', 1800),
			queued: !!access(`${DIR}/request`),
			cron: D.cron_installed(readfile(CRONTAB)),
		};

		if (last != null)
			out.last_update = last;

		const next = D.next_slot(set.schedule, set.update_at, now);

		if (next != null)
			out.next_update = next;

		respond(ctx, out);
	});
}

function m_log(ctx, args) {
	let limit = args.limit;

	// rpcd fills declared arguments the caller left out with their type's zero value.
	if (limit == null || limit === 0)
		limit = 50;

	if (type(limit) != 'int' || limit < 1 || limit > D.LOG_LEN)
		return fail(ctx, 'invalid', `limit must be 1..${D.LOG_LEN}`, { limit: 'out-of-range' });

	configs(ctx, ['dhcp'], (cfg) => {
		respond(ctx, D.log_view(D.log_state(load('log')), limit, D.query_log_active(D.main_dnsmasq(cfg.dhcp))));
	});
}

/** statistics (#294): 24 h or 7 days of the query log, and one device's figures. */
function m_stats(ctx, args) {
	const range = args.range == null || args.range == '' ? '24h' : args.range;
	const client = args.client == null || args.client == '' ? null : args.client;

	if (!(range in ['24h', '7d']))
		return fail(ctx, 'invalid', 'range must be 24h or 7d', { range: 'bad-value' });

	if (client != null && (type(client) != 'string' || !match(client, /^[0-9A-Fa-f.:?]{1,45}$/)))
		return fail(ctx, 'invalid', 'bad client address', { client: 'bad-value' });

	configs(ctx, ['dhcp'], (cfg) => {
		const on = D.query_log_active(D.main_dnsmasq(cfg.dhcp));
		const now = time();

		respond(ctx, D.ins_view(on ? D.ins_prune(D.ins_state(load('insights')), now) : D.ins_state(null), range, client, now, on));
	});
}

function m_set_upstream(ctx, args) {
	stage(ctx, (cfg) => D.upstream_ops(cfg, args));
}

function m_set_filtering(ctx, args) {
	const req = {};

	// Only the keys the caller sent (rpcd leaves out the declared ones it did not get).
	for (let k in ['enabled', 'schedule', 'update_at', 'allow', 'query_log', 'rebind_protection'])
		if (k in args)
			req[k] = args[k];

	stage(ctx, (cfg) => {
		const r = D.filtering_ops(cfg, req);
		const sec = D.main_dnsmasq(cfg.dhcp);

		// The servers-file exists before dnsmasq restarts with it (empty until the cron job compiles).
		if (!r[1] && req.enabled === true && sec) {
			const path = D.servers_path(sec);

			// dnsmasq reads it as user dnsmasq: world-readable whatever rpcd's umask (it holds no secret).
			if (access(D.confdir_of(sec)) && !access(path) && writefile(path, '') != null)
				chmod(path, 0644);
		}

		return r;
	});
}

function m_set_lists(ctx, args) {
	stage(ctx, (cfg) => D.lists_ops(cfg, args.lists));
}

function m_set_group(ctx, args) {
	stage(ctx, (cfg) => D.group_ops(cfg, args.tag, args.lists));
}

function m_update(ctx) {
	mkdir('/tmp/orbo', 0755);
	mkdir(DIR, 0755);

	if (!writefile(`${DIR}/request`, `${time()}\n`))
		return fail(ctx, 'unknown', 'cannot queue the update');

	respond(ctx, { queued: true });
}

// rpcd passes a ucode plugin only the arguments its signature declares (plus ubus_rpc_session) and
// leaves out the ones the caller did not send, so setFiltering declares every key it reads and a
// partial update still tells "off" from "not sent". Values are checked by orbo.dns itself.
return {
	'orbo.dns': {
		status: { args: {}, call: handler(m_status) },
		log: { args: { limit: 0 }, call: handler(m_log) },
		stats: { args: { range: '', client: '' }, call: handler(m_stats) },
		setUpstream: { args: { mode: '', servers: [], doh: [] }, call: handler(m_set_upstream) },
		setFiltering: {
			args: { enabled: true, schedule: '', update_at: '', allow: [], query_log: true, rebind_protection: true },
			call: handler(m_set_filtering),
		},
		setLists: { args: { lists: [] }, call: handler(m_set_lists) },
		setGroup: { args: { tag: '', lists: [] }, call: handler(m_set_group) },
		update: { args: {}, call: handler(m_update) },
	},
};
