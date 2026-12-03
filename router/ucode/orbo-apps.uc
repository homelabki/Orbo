// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// apps (#78): rpcd ucode plugin, ubus object `orbo.apps` (docs/api.md › orbo.apps): per-application
// traffic from netifyd (optional package, feature `netifyd`).
// - status: installed, on, running, whether /etc/netifyd.conf is Orbo's local-only one, and what
//   the cron collector (/usr/libexec/orbo-apps) added up in /tmp/orbo/apps/usage.json;
// - setEnabled: on writes the local-only netifyd.conf, sets netifyd.enabled and (re)starts it;
//   off stops and disables it. Not staged through safe apply: netifyd only watches a copy of the
//   traffic (passive capture), it changes nothing on the network;
// - reset: clears the counters.
// No daemon of Orbo's own; the only processes started are netifyd's init script and `pidof`.

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as A from 'orbo.apps';

const DIR = getenv('ORBO_APPS_DIR') ?? A.DIR;
const ROOT = getenv('ORBO_ROOT') ?? '';
const INIT = '/etc/init.d/netifyd';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, STATUS[kind]);
	return null;
}

function guarded(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.apps: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function load() {
	try {
		return json(fs.readfile(`${DIR}/usage.json`) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function save(data) {
	fs.mkdir('/tmp/orbo', 0700);
	fs.mkdir(DIR, 0700);

	const path = `${DIR}/usage.json`, tmp = `${path}.tmp`;
	const f = fs.open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(sprintf('%J', data));
	f.close();

	return fs.rename(tmp, path);
}

const installed = () => !!fs.access(`${ROOT}${INIT}`);

function section() {
	const list = [];

	cursor().foreach('netifyd', 'netifyd', (s) => { push(list, s); });
	return A.uci_section(list);
}

function enabled() {
	const name = section();

	return A.service_enabled(name ? cursor().get('netifyd', name, 'enabled') : null, fs.lsdir(`${ROOT}/etc/rc.d`));
}

const NETIFYD = '/usr/sbin/netifyd';

/** A process whose executable is netifyd's. */
function is_netifyd(pid) {
	if (match(`${pid}`, /^[0-9]+$/) == null)
		return false;

	if (fs.readlink(`${ROOT}/proc/${pid}/exe`) == NETIFYD)
		return true;

	// The exe link may be unreadable (another mount namespace, dropped privileges): its name, read
	// as a stream (proc files report size 0).
	const f = fs.open(`${ROOT}/proc/${pid}/comm`, 'r');
	const comm = f ? trim(f.read('all') ?? '') : '';

	f?.close();

	return comm == 'netifyd';
}

/**
 * Whether netifyd runs (#236). Its pid file first, else every /proc entry, by executable. Not
 * /proc/<pid>/cmdline, which proved unreliable on the router (#241), nor a `pidof` subprocess
 * (the CI check failed intermittently with both while netifyd was running).
 */
function running() {
	if (is_netifyd(trim(fs.readfile(`${ROOT}/var/run/netifyd/netifyd.pid`) ?? '')))
		return true;

	for (let pid in (fs.lsdir(`${ROOT}/proc`) ?? []))
		if (is_netifyd(pid))
			return true;

	return false;
}

function status() {
	if (!installed())
		return { installed: false, enabled: false, running: false, local_only: false, apps: [], days: [] };

	const now = time();
	const old = load();
	const s = A.rollover(A.check_state(old, now, A.day_key(now)), A.day_key(now), A.midnight(now));
	const out = {
		installed: true,
		enabled: enabled(),
		running: running(),
		local_only: A.local_only(fs.readfile(`${ROOT}${A.CONF}`)),
		...A.view(s),
	};

	// Nothing counted yet: no "since" to show.
	if (old == null)
		delete out.since;

	return out;
}

/** Writes Orbo's local-only netifyd.conf (tmp + rename, 0644). */
function write_conf() {
	const path = `${ROOT}${A.CONF}`, tmp = `${path}.orbo-tmp`;
	const f = fs.open(tmp, 'w', 0644);

	if (!f)
		return false;

	f.write(A.conf_text());
	f.close();
	fs.chmod(tmp, 0644);

	return fs.rename(tmp, path);
}

function m_status(req) {
	return status();
}

function m_set_enabled(req, args) {
	if (type(args.enabled) != 'bool')
		return fail(req, 'invalid', 'enabled must be true or false', { enabled: 'required' });

	if (!installed())
		return fail(req, 'not-found', 'netifyd is not installed', { package: 'not-found' });

	const c = cursor();
	let name = section();

	if (args.enabled && !write_conf())
		return fail(req, 'unknown', `cannot write ${A.CONF}`);

	if (name == null) {
		name = 'config';
		c.set('netifyd', name, 'netifyd');
		c.set('netifyd', name, 'autoconfig', '1');
	}

	c.set('netifyd', name, 'enabled', args.enabled ? '1' : '0');

	if (!c.commit('netifyd'))
		return fail(req, 'unknown', 'cannot save /etc/config/netifyd');

	if (args.enabled) {
		system(`${INIT} enable >/dev/null 2>&1`);
		system(`${INIT} restart >/dev/null 2>&1`);
	}
	else {
		system(`${INIT} stop >/dev/null 2>&1`);
		system(`${INIT} disable >/dev/null 2>&1`);
	}

	return status();
}

function m_reset(req) {
	const lock = `${DIR}/lock`;

	fs.mkdir('/tmp/orbo', 0700);
	fs.mkdir(DIR, 0700);

	if (!fs.mkdir(lock, 0700))
		return fail(req, 'conflict', 'the collector is running, try again in a few seconds');

	const now = time();
	const old = load();
	const s = A.fresh(now, A.day_key(now));

	// The export already counted stays counted: the next one starts the new totals.
	if (type(old?.mtime) == 'int')
		s.mtime = old.mtime;

	const saved = save(s);

	fs.rmdir(lock);

	if (!saved)
		return fail(req, 'unknown', `cannot write ${DIR}/usage.json`);

	return status();
}

return {
	'orbo.apps': {
		status: { args: {}, call: guarded(m_status) },
		setEnabled: { args: { enabled: false }, call: guarded(m_set_enabled) },
		reset: { args: {}, call: guarded(m_reset) },
	},
};
