// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.speedtest`, speed test (#61, docs/api.md).
//
// No daemon and nothing scheduled: `start` (an explicit user action) launches the one-shot runner
// /usr/libexec/orbo-speedtest detached and returns at once; `status` reads the progress it writes
// to /tmp/orbo/speedtest. One run at a time (a lock directory). Results stay in RAM unless
// orbo.speedtest.persist=1 (off by default).

'use strict';

import { readfile, open, rename, mkdir, rmdir, unlink, stat, access, readlink, lsdir, realpath } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as S from 'orbo.speedtest';
import { proc } from 'orbo.proc';

const P = proc({ readlink, lsdir, realpath });

const DIR = getenv('ORBO_SPEEDTEST_DIR') ?? S.DIR;
const RUNNER = getenv('ORBO_SPEEDTEST_BIN') ?? '/usr/libexec/orbo-speedtest';
const MWAN3 = '/usr/sbin/mwan3';
/** The runner is a ucode script: its process runs the interpreter. */
const UCODE = '/usr/bin/ucode';
const LIMIT_MAX = S.MAX_HISTORY;

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 5);
	return conn;
}

function load(path) {
	try {
		return json(readfile(path) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function save(path, data) {
	const tmp = `${path}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(sprintf('%J', data));
	f.close();

	return rename(tmp, path);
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
			warn(`orbo.speedtest: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function config() {
	return S.settings(cursor().get_all('orbo', 'speedtest'));
}

/** RAM history, or the flash copy after a reboot when persistence is on. */
function history(cfg) {
	const ram = load(`${DIR}/history.json`);

	return S.check_history(ram ?? (cfg.persist ? load(cfg.db) : null));
}

/** The pid in the runner's state is a ucode process (#241: by executable, not cmdline). */
function alive(pid) {
	return P.pid_running(pid, P.real(UCODE));
}

function lock_time() {
	return stat(`${DIR}/lock`)?.mtime;
}

function is_running(st) {
	return S.running(st, lock_time(), alive, time());
}

function lines() {
	return S.wan_lines(bus()?.call('network.interface', 'dump'));
}

function view_status(cfg) {
	const st = load(`${DIR}/state.json`);
	const hist = history(cfg);

	return S.view(st, is_running(st), hist[0], cfg);
}

function view_settings(cfg) {
	const out = {
		persist: cfg.persist,
		db: cfg.db,
		download_url: cfg.download_url,
		upload_url: cfg.upload_url,
		ping_host: cfg.ping_host,
		server: S.url_host(cfg.download_url),
		duration: cfg.duration,
		streams: cfg.streams,
		limit_mb: cfg.limit_mb,
		lines: lines(),
		mwan3: !!access(MWAN3, 'x'),
	};
	const saved = stat(cfg.db);

	if (saved)
		out.saved_at = saved.mtime;

	return out;
}

function m_status(req) {
	return view_status(config());
}

function m_start(req, args) {
	const cfg = config();
	const wanted = type(args.iface) == 'string' ? args.iface : '';

	if (wanted != '' && !match(wanted, /^[A-Za-z0-9_]{1,32}$/))
		return fail(req, 'invalid', 'iface is not a valid interface name', { iface: 'bad-value' });

	const pick = S.pick_line(lines(), wanted, !!access(MWAN3, 'x'));

	if (!pick[0])
		return fail(req, 'invalid', 'no internet line to test', pick[1]);

	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);

	if (!mkdir(`${DIR}/lock`, 0700)) {
		const st = load(`${DIR}/state.json`);

		if (is_running(st))
			return fail(req, 'conflict', 'a speed test is already running');

		// The previous run died without cleaning up: take over its lock.
		rmdir(`${DIR}/lock`);

		if (!mkdir(`${DIR}/lock`, 0700))
			return fail(req, 'conflict', 'a speed test is already running');
	}

	unlink(`${DIR}/cancel`);
	save(`${DIR}/state.json`, { state: 'running', phase: 'starting', progress: 0, started: time(), iface: pick[0].iface });

	// Detached one-shot process: the shell backgrounds it and returns at once.
	system(`${RUNNER} run ${S.sh_quote(pick[0].iface)} </dev/null >/dev/null 2>&1 &`);

	return view_status(cfg);
}

function m_cancel(req) {
	const cfg = config();
	const st = load(`${DIR}/state.json`);

	if (is_running(st)) {
		const f = open(`${DIR}/cancel`, 'w', 0600);

		if (f) {
			f.write('1\n');
			f.close();
		}
	}
	else if (lock_time() != null) {
		rmdir(`${DIR}/lock`);
	}

	return view_status(cfg);
}

function m_history(req, args) {
	// rpcd fills declared arguments the caller left out with their type's zero value.
	const limit = args.limit || 10;

	if (type(limit) != 'int' || limit < 1 || limit > LIMIT_MAX)
		return fail(req, 'invalid', `limit must be 1..${LIMIT_MAX}`, { limit: 'out-of-range' });

	return { results: slice(history(config()), 0, limit) };
}

function m_settings(req) {
	return view_settings(config());
}

function m_configure(req, args) {
	if (type(args.persist) != 'bool')
		return fail(req, 'invalid', 'persist must be true or false', { persist: 'required' });

	const c = cursor();

	if (c.get('orbo', 'speedtest') != 'speedtest')
		c.set('orbo', 'speedtest', 'speedtest');

	c.set('orbo', 'speedtest', 'persist', args.persist ? '1' : '0');

	if (!c.commit('orbo'))
		return fail(req, 'unknown', 'cannot save /etc/config/orbo');

	const cfg = config();

	if (cfg.persist) {
		const list = S.check_history(load(`${DIR}/history.json`));

		if (length(list)) {
			mkdir('/etc/orbo', 0700);
			save(cfg.db, S.snapshot(list));
		}
	}
	else if (stat(cfg.db)) {
		unlink(cfg.db);	// off means nothing of it stays on flash
	}

	return view_settings(cfg);
}

return {
	'orbo.speedtest': {
		status: { args: {}, call: guard(m_status) },
		start: { args: { iface: '' }, call: guard(m_start) },
		cancel: { args: {}, call: guard(m_cancel) },
		history: { args: { limit: 10 }, call: guard(m_history) },
		settings: { args: {}, call: guard(m_settings) },
		configure: { args: { persist: false }, call: guard(m_configure) },
	},
};
