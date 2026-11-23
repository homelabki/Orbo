// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.traffic`, traffic counters (#41, docs/api.md).
//
// Read-only views of what the cron sampler (/usr/libexec/orbo-traffic) keeps in RAM under
// /tmp/orbo/traffic, plus the one setting the UI changes: hourly persistence to flash
// (orbo.traffic.persist, off by default). No daemon, no process started here; every call reads a
// few small JSON files and returns.

'use strict';

import { readfile, open, rename, mkdir, unlink, stat, access } from 'fs';
import { cursor } from 'uci';
import * as T from 'orbo.traffic';

const DIR = getenv('ORBO_TRAFFIC_DIR') ?? '/tmp/orbo/traffic';
const CRONTAB = getenv('ORBO_CRONTAB') ?? '/etc/crontabs/root';
const SAMPLER = '/usr/libexec/orbo-traffic';
const NLBW = '/usr/sbin/nlbw';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

function load(name) {
	try {
		return json(readfile(`${DIR}/${name}.json`) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function rings(names) {
	const out = {};

	for (let n in names)
		out[n] = T.ring_check(n, load(n));

	return out;
}

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, STATUS[kind]);
	return null;
}

function guard(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.traffic: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function config() {
	return T.settings(cursor().get_all('orbo', 'traffic'));
}

/** True when the sampler's cron line is installed (uci-defaults/90-orbo). */
function cron_installed() {
	for (let line in split(readfile(CRONTAB) ?? '', '\n')) {
		line = trim(line);

		if (substr(line, 0, 1) != '#' && index(line, `${SAMPLER} sample`) >= 0)
			return true;
	}

	return false;
}

function view_settings(cfg) {
	const st = T.check_state(load('state'));
	const out = {
		persist: cfg.persist,
		save_interval: cfg.save_interval,
		db: cfg.db,
		source: st.src ?? 'none',
		nlbwmon: !!access(NLBW, 'x'),
		cron: cron_installed(),
	};
	const saved = stat(cfg.db);

	if (saved)
		out.saved_at = saved.mtime;

	if (st.t != null)
		out.last_sample = st.t;

	return out;
}

/** Writes the hourly history to flash now, unless it was written less than save_interval ago. */
function save_now(cfg, now) {
	const saved = stat(cfg.db);

	if (!T.save_due({ saved_at: saved?.mtime }, cfg, now))
		return;

	const st = T.check_state(load('state'));
	const snap = T.snapshot(st, T.ring_check('h1', load('h1')), now);
	const tmp = `${cfg.db}.tmp`;

	mkdir('/etc/orbo', 0700);

	const f = open(tmp, 'w', 0600);

	if (!f)
		return;

	f.write(sprintf('%J', snap));
	f.close();
	rename(tmp, cfg.db);
}

function m_summary(req, args) {
	const limit = args.limit ?? 10;

	if (type(limit) != 'int' || limit < 0 || limit > T.MAX_CLIENTS)
		return fail(req, 'invalid', 'limit must be 0..256', { limit: 'out-of-range' });

	return T.summary(load('state'), rings(['m1', 'm5', 'h1']), time(), { limit });
}

function m_series(req, args) {
	const q = {};

	// rpcd fills declared arguments the caller left out with their type's zero value.
	for (let k in ['scope', 'id', 'range'])
		if (type(args[k]) == 'string' && length(args[k]))
			q[k] = args[k];

	if (args.step != null && args.step !== 0)
		q.step = args.step;

	const v = T.series_query(q);

	if (v[1])
		return fail(req, 'invalid', 'invalid series query', v[1]);

	return T.series(load('state'), rings([T.series_ring(v[0])]), v[0], time());
}

function m_settings(req) {
	return view_settings(config());
}

function m_configure(req, args) {
	if (type(args.persist) != 'bool')
		return fail(req, 'invalid', 'persist must be true or false', { persist: 'required' });

	const c = cursor();

	if (c.get('orbo', 'traffic') != 'traffic')
		c.set('orbo', 'traffic', 'traffic');

	c.set('orbo', 'traffic', 'persist', args.persist ? '1' : '0');

	if (!c.commit('orbo'))
		return fail(req, 'unknown', 'cannot save /etc/config/orbo');

	const cfg = config();

	if (cfg.persist)
		save_now(cfg, time());
	else if (stat(cfg.db))
		unlink(cfg.db);	// off means nothing of it stays on flash

	return view_settings(cfg);
}

return {
	'orbo.traffic': {
		summary: { args: { limit: 10 }, call: guard(m_summary) },
		series: { args: { scope: '', id: '', range: '', step: 0 }, call: guard(m_series) },
		settings: { args: {}, call: guard(m_settings) },
		configure: { args: { persist: false }, call: guard(m_configure) },
	},
};
