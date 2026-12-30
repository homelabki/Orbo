// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.speedtest`, speed test (#61, docs/api.md).
//
// No daemon. `start` (an explicit user action) launches the one-shot runner
// /usr/libexec/orbo-speedtest detached and returns at once; `status` reads the progress it writes
// to /tmp/orbo/speedtest. One run at a time (a lock directory). Results stay in RAM unless
// orbo.speedtest.persist=1 (off by default). `schedule` and `setSchedule` (#397): tests at a chosen time,
// off by default, run by busybox crond through /usr/libexec/orbo-speedsched.

'use strict';

import { readfile, open, rename, mkdir, rmdir, unlink, stat, access, readlink, lsdir, realpath } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as S from 'orbo.speedtest';
import * as Q from 'orbo.speedsched';
import * as A from 'orbo.allowance';
import { proc } from 'orbo.proc';
import * as R from 'orbo.rpc';
import { files, sh_quote } from 'orbo.files';

const F = files({ readfile, open, rename });
const load = F.load, save = F.save;

const P = proc({ readlink, lsdir, realpath });

const DIR = getenv('ORBO_SPEEDTEST_DIR') ?? S.DIR;
const RUNNER = getenv('ORBO_SPEEDTEST_BIN') ?? '/usr/libexec/orbo-speedtest';
const APPLY = `${getenv('ORBO_STATE_DIR') ?? '/var/run/orbo'}/apply.json`;
const MWAN3 = '/usr/sbin/mwan3';
/** The runner is a ucode script: its process runs the interpreter. */
const UCODE = '/usr/bin/ucode';
const LIMIT_MAX = S.MAX_HISTORY;

let conn = null;

function bus() {
	conn ??= connect(null, 5);
	return conn;
}

const fail = R.fail;
const guard = R.guard('orbo.speedtest');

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

	if (!S.claim({ readfile, open, rename, mkdir, rmdir, unlink }, DIR, () => is_running(load(`${DIR}/state.json`)),
		{ state: 'running', phase: 'starting', progress: 0, started: time(), iface: pick[0].iface }))
		return fail(req, 'conflict', 'a speed test is already running');

	// Detached one-shot process: the shell backgrounds it and returns at once.
	system(`${RUNNER} run ${sh_quote(pick[0].iface)} </dev/null >/dev/null 2>&1 &`);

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

/* scheduled speed tests (#397) */

function m_schedule(req) {
	const c = cursor(), scfg = config(), hist = history(scfg), limits = {};
	const ram = load(`${DIR}/${Q.STATE}`);

	for (let i, l in A.config(c.get_all(A.CONFIG)))
		limits[i] = l.limit;

	return Q.view(
		Q.config(c.get_all('orbo')), Q.check_state(ram ?? load(Q.DB)), lines(), !!access(MWAN3, 'x'), limits,
		S.url_host(scfg.download_url),
		(iface, l) => Q.estimate(S, scfg, l, filter(hist, (r) => r.iface == iface)[0])
	);
}

function m_set_schedule(req, args) {
	const c = cursor();
	const r = Q.check_set(args, Q.config(c.get_all('orbo')));

	if (!r[0])
		return fail(req, 'invalid', 'invalid speed test schedule, nothing changed', r[1]);

	// A rollback would put /etc/config/orbo back as it was, and this setting with it.
	const ap = load(APPLY);

	if (ap?.state == 'confirming' && clock(true)[0] < (ap.deadline ?? 0) + 5)
		return fail(req, 'conflict', 'a change waits for Keep: keep or revert it first');

	for (let name, s in r[0]) {
		if (c.get('orbo', name) != s['.type'])
			c.set('orbo', name, s['.type']);

		for (let k, v in s)
			if (k != '.type')
				c.set('orbo', name, k, v);
	}

	if (!c.commit('orbo'))
		return fail(req, 'unknown', 'cannot save /etc/config/orbo');

	if (system(`${Q.SCRIPT} cron </dev/null >/dev/null 2>&1`, 10000) != 0)
		return fail(req, 'unknown', 'saved, but the crontab could not be written');

	return m_schedule(req);
}

return {
	'orbo.speedtest': {
		status: { args: {}, call: guard(m_status) },
		start: { args: { iface: '' }, call: guard(m_start) },
		cancel: { args: {}, call: guard(m_cancel) },
		history: { args: { limit: 10 }, call: guard(m_history) },
		settings: { args: {}, call: guard(m_settings) },
		configure: { args: { persist: false }, call: guard(m_configure) },
		schedule: { args: {}, call: guard(m_schedule) },
		setSchedule: {
			args: { enabled: false, frequency: '', day: '', time: '', lines: [] },
			call: guard(m_set_schedule),
		},
	},
};
