// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.terminal`, a root shell in the browser (#202, docs/api.md).
//
// No daemon and no shell CGI: `open` (an explicit user action, ACL write scope) starts one ttyd for
// one browser through the detached watchdog /usr/libexec/orbo-terminal, waits until it listens and
// returns where to connect. ttyd listens only on the LAN device (in bridge mode the address the
// browser reached Orbo on, #284), on port 8890, under a random 128-bit base path, accepts one client
// and exits when it leaves; the watchdog stops it when nobody connects within a minute or the shell
// stays idle for 30 minutes. `close` stops it at once.
// ttyd is optional (feature `terminal`): Orbo's build orbo-ttyd (#284), else OpenWrt's ttyd
// (installed without its scripts so the stock ttyd service never starts).

'use strict';

import { readfile, readlink, lsdir, realpath, open, rename, mkdir, unlink, rmdir, access, popen } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import { is_bridge } from 'orbo.wan';
import * as T from 'orbo.terminal';
import { proc } from 'orbo.proc';

const P = proc({ readlink, lsdir, realpath });

const DIR = getenv('ORBO_TERMINAL_DIR') ?? T.DIR;
const RUNNER = getenv('ORBO_TERMINAL_BIN') ?? '/usr/libexec/orbo-terminal';
const LOGIN = '/bin/login';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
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
			warn(`orbo.terminal: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function random_hex(bytes) {
	const raw = readfile('/dev/urandom', bytes);

	return type(raw) == 'string' && length(raw) >= bytes ? hexenc(substr(raw, 0, bytes)) : null;
}

/** The process is a ttyd (its executable: reading another process's cmdline proved unreliable on the router). */
function alive(pid) {
	return P.pid_running(pid, T.TTYDS);
}

function session_pid(sess) {
	return T.valid_hex(sess?.id, 16) ? int(trim(readfile(`${DIR}/${sess.id}/pid`) ?? '')) : 0;
}

/** Stops ttyd (TERM, then KILL after 2 s). */
function stop(pid) {
	if (!alive(pid))
		return;

	system(`kill ${pid} 2>/dev/null`);

	for (let i = 0; i < 20 && alive(pid); i++)
		sleep(100);

	if (alive(pid))
		system(`kill -9 ${pid} 2>/dev/null`);
}

/** Ends the current session, if any: its watchdog sees the session file go and cleans up. */
function close_current() {
	const sess = load(`${DIR}/session.json`);

	if (!sess)
		return false;

	unlink(`${DIR}/session.json`);

	const pid = session_pid(sess);

	stop(pid);

	if (pid > 0)
		system(`logger -t orbo-terminal ${T.sh_quote('terminal closed')}`);

	return true;
}

function write_private(path, data) {
	const f = open(path, 'w', 0600);

	if (!f)
		return false;

	f.write(data);
	f.close();

	return true;
}

/**
 * ttyd reads PEM; Orbo's certificate and key are DER (px5g -der). PEM copies go in the session's
 * own directory (mode 0600, removed with it); PEM files are used as they are.
 */
function pem_files(sess) {
	const crt = readfile(sess.cert), key = readfile(sess.key);

	if (!length(crt) || !length(key))
		return false;

	if (!T.is_pem(crt)) {
		const path = `${DIR}/${sess.id}/tls.crt`;

		if (!write_private(path, T.pem(crt, 'CERTIFICATE')))
			return false;

		sess.cert = path;
	}

	if (!T.is_pem(key)) {
		const label = T.der_key_label(key), path = `${DIR}/${sess.id}/tls.key`;

		if (!label || !write_private(path, T.pem(key, label)))
			return false;

		sess.key = path;
	}

	return true;
}

function log_tail(path) {
	const lines = filter(split(trim(readfile(path) ?? ''), '\n'), (l) => l != '');

	return slice(lines, -2);
}

function sh_out(cmd) {
	const p = popen(cmd, 'r');

	if (!p)
		return '';

	const out = p.read('all') ?? '';

	p.close();

	return out;
}

/**
 * Why ttyd did not start: its last stderr lines (kept by the watchdog in <id>.log when ttyd ended
 * before anyone connected, else still in the session directory) and, #271, its lines in the system
 * log since the session started (OpenWrt's ttyd logs there).
 */
function why_not(sess) {
	const kept = `${DIR}/${sess.id}.log`;
	const lines = [...log_tail(kept), ...log_tail(`${DIR}/${sess.id}/ttyd.log`),
		...T.syslog_tail(sh_out('logread -t -e ttyd 2>/dev/null | tail -n 50'), sess.started, 3)];

	unlink(kept);

	return join(' ', lines);
}

/** The /proc/net/tcp listener `open` waits for, or ttyd's end (the watchdog removed its directory or kept its log). */
function started(sess) {
	if (index(T.listening(readfile('/proc/net/tcp'), T.PORT), sess.address) >= 0)
		return true;

	return access(`${DIR}/${sess.id}`) && !access(`${DIR}/${sess.id}.log`) ? null : false;
}

/** #284: lan, wwan and bridge mode, for T.listen_on. */
function addresses(host) {
	const c = cursor();
	const cfg = { network: c.get_all('network') ?? {} };
	const bridge = is_bridge(cfg);

	return {
		bridge,
		lan: bus()?.call('network.interface.lan', 'status'),
		wwan: bridge ? bus()?.call('network.interface.wwan', 'status') : null,
		host,
	};
}

function m_open(req, args) {
	if (args.tls != null && type(args.tls) != 'bool')
		return fail(req, 'invalid', 'tls must be true or false', { tls: 'bad-value' });

	if (args.host != null && type(args.host) != 'string')
		return fail(req, 'invalid', 'host must be a string', { host: 'bad-value' });

	const tls = args.tls === true;
	const ttyd = T.pick_ttyd((p) => access(p, 'x'));

	if (!ttyd)
		return fail(req, 'not-found', 'ttyd is not installed', { package: 'not-found' });

	const lan = T.listen_on(addresses(args.host));

	if (!lan)
		return fail(req, 'not-found', 'the LAN has no IPv4 address', { interface: 'not-found' });

	let cert = null, key = null;

	if (tls) {
		const c = cursor();

		cert = c.get('uhttpd', 'orbo', 'cert');
		key = c.get('uhttpd', 'orbo', 'key');

		if (!T.valid_file(cert) || !T.valid_file(key) || !access(cert, 'r') || !access(key, 'r'))
			return fail(req, 'not-found', "Orbo's HTTPS certificate is missing", { tls: 'not-found' });
	}

	close_current();

	if (length(T.listening(readfile('/proc/net/tcp'), T.PORT)))
		return fail(req, 'conflict', `port ${T.PORT} is in use`, { port: 'exists' });

	// Stale logs of sessions whose ttyd ended after `open` gave up.
	for (let n in lsdir(DIR) ?? [])
		if (match(n, /^[0-9a-f]{16}\.log$/))
			unlink(`${DIR}/${n}`);

	const sess = {
		id: random_hex(8),
		ttyd,
		secret: random_hex(16),
		port: T.PORT,
		device: lan.device,
		address: lan.address,
		tls,
		cert,
		key,
		shell: access(LOGIN, 'x') ? [LOGIN, '-f', 'root'] : ['/bin/ash', '-l'],
		started: time(),
		connect_s: T.CONNECT_S,
		idle_s: T.IDLE_S,
	};
	const bad = T.issues(sess);

	if (length(keys(bad)))
		return fail(req, 'invalid', 'cannot start the terminal', bad);

	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);
	mkdir(`${DIR}/${sess.id}`, 0700);

	if (tls && !pem_files(sess)) {
		rmdir(`${DIR}/${sess.id}`);
		return fail(req, 'not-found', "Orbo's HTTPS certificate cannot be read", { tls: 'not-found' });
	}

	if (!save(`${DIR}/session.json`, sess))
		return fail(req, 'unknown', `cannot write ${DIR}/session.json`);

	// Detached one-shot watchdog: the shell backgrounds it and returns at once.
	system(`${RUNNER} run ${sess.id} </dev/null >/dev/null 2>&1 &`);

	for (let waited = 0; ; waited += 100) {
		const up = started(sess);

		if (up)
			break;

		if (up === false || waited >= T.START_MS) {
			const why = why_not(sess);
			// #284: OpenWrt's ttyd exits at once against snapshot's libwebsockets 5.1 (#271).
			const hint = ttyd == T.TTYD ? " (OpenWrt's ttyd; Orbo's build works where it does not: apk add orbo-ttyd)" : '';

			close_current();
			// #310: fields.ttyd 'stock' lets the page offer to install orbo-ttyd.
			return fail(req, 'unknown', `ttyd did not start${why != '' ? `: ${why}` : ''}${hint}`,
				ttyd == T.TTYD ? { ttyd: 'stock' } : null);
		}

		sleep(100);
	}

	system(`logger -t orbo-terminal ${T.sh_quote(`terminal opened on ${lan.address}:${T.PORT} (${lan.interface}, ${lan.device}, ${ttyd})`)}`);

	return T.view(sess);
}

function m_close(req) {
	return { closed: close_current() };
}

return {
	'orbo.terminal': {
		// #310: rpcd refuses any argument missing here with UBUS_STATUS_INVALID_ARGUMENT before m_open
		// runs (no error body): `host` (#284) must be declared.
		open: { args: { tls: false, host: '' }, call: guard(m_open) },
		close: { args: {}, call: guard(m_close) },
	},
};
