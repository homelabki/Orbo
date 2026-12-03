// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// tailscale (#209): rpcd ucode plugin, ubus object `orbo.tailscale` (docs/api.md › orbo.tailscale).
// Tailscale (package `tailscale`, optional feature `tailscale`, not a dependency of orbo) is
// installed through `orbo.packages install`; this plugin drives its CLI:
// - status: LocalAPI `status` and `prefs` over tailscaled's Unix socket (ucode-mod-socket), else
//   `tailscale status --json` + `tailscale debug prefs`;
// - setEnabled: the init script (enable + start / stop + disable);
// - login / logout: `tailscale login` / `tailscale logout` started detached (they wait on
//   Tailscale's servers), with their pid, log and exit code in /var/run/orbo/tailscale; the login
//   URL comes back in `status` (AuthURL), an auth key goes in a 0600 file (`--auth-key=file:…`),
//   never on a command line;
// - setOptions: `tailscale set` (exit node, LAN routes, accept routes): Tailscale's own settings,
//   not UCI;
// - setFirewall: the `tailscale` zone for tailscale0, staged through `orbo.apply` (safe apply).
// No daemon of Orbo's own. Every argument is shell-quoted. rpcd serves `uci` and `orbo.apply` from
// this process, so both are called asynchronously (conn.defer), as in orbo-vpn.uc.

'use strict';

import { readfile, open, mkdir, unlink, popen, lsdir, access, chmod, readlink, realpath } from 'fs';
import { connect } from 'ubus';
import * as T from 'orbo.tailscale';
import { proc } from 'orbo.proc';

const P = proc({ readlink, lsdir, realpath });

const ROOT = getenv('ORBO_ROOT') ?? '';
const DIR = getenv('ORBO_TAILSCALE_DIR') ?? T.DIR;
const CLI = '/usr/sbin/tailscale';
const INIT = '/etc/init.d/tailscale';
const CONFIGS = ['network', 'firewall'];
const LOGIN_TIMEOUT = '600s';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (as in orbo-vpn.uc) ────────────────────────────── */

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

	if (fields && length(fields))
		error.fields = fields;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		warn(`orbo.tailscale: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
		fail(ctx, 'unknown', `${e}`);
	}
}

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

/** `uci get` of network and firewall for the caller's session (committed + staged). */
function configs(ctx, done, i, out) {
	i ??= 0;
	out ??= {};

	if (i >= length(CONFIGS))
		return done(out);

	const args = { config: CONFIGS[i] };

	if (ctx.sid)
		args.ubus_rpc_session = ctx.sid;

	acall(ctx, 'uci', 'get', args, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', `uci get ${CONFIGS[i]} denied`);

		out[CONFIGS[i]] = rc == UBUS_STATUS_OK ? (data?.values ?? {}) : {};
		configs(ctx, done, i + 1, out);
	});
}

function handler(fn, needs_session) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		guard(ctx, () => {
			if (needs_session && !ctx.sid)
				return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

			fn(ctx, req.args ?? {});
		});

		return ctx.done ? null : req.defer();
	};
}

/* ── the CLI ─────────────────────────────────────────────────────────── */

/** [output, exit code] of a short command. */
function run(cmd) {
	const p = popen(cmd, 'r');

	if (!p)
		return [null, -1];

	const out = p.read('all');

	return [out, p.close()];
}

// orbo-tailscale (#230) links /usr/sbin/tailscale into /tmp at boot: a link counts before it is unpacked.
const installed = () => !!access(`${ROOT}${CLI}`) || readlink(`${ROOT}${CLI}`) != null;

function enabled() {
	for (let n in lsdir(`${ROOT}/etc/rc.d`) ?? [])
		if (match(n, /^S[0-9]+tailscale$/))
			return true;

	return false;
}

/** The detached login/logout: { action, pid, alive, rc, log }, or null. */
function job() {
	let meta;

	try {
		meta = json(readfile(`${DIR}/job.json`) ?? 'null');
	}
	catch (e) {
		meta = null;
	}

	if (type(meta) != 'object')
		return null;

	const pid = trim(readfile(`${DIR}/job.pid`) ?? '');
	const rc = readfile(`${DIR}/job.rc`);
	// The CLI's process, by executable (#241): /usr/sbin/tailscale links to tailscaled, or into /tmp (#230).
	const alive = rc == null && (pid == '' ? time() - (meta.started ?? 0) < 10 : P.pid_running(pid, P.real(`${ROOT}${CLI}`)));

	return { action: meta.action, pid: match(pid, /^[0-9]+$/) ? pid : null, alive: !!alive, rc: rc == null ? null : +trim(rc), log: readfile(`${DIR}/job.log`) };
}

function stop_job() {
	const j = job();

	if (j?.alive && j.pid)
		system(`kill ${j.pid} >/dev/null 2>&1`);
}

/** Starts `tailscale <args>` detached; `action` is what status reports while it runs. */
function start_job(action, args) {
	stop_job();
	mkdir('/var/run/orbo', 0700);
	mkdir(DIR, 0700);

	for (let f in ['job.pid', 'job.rc', 'job.log'])
		unlink(`${DIR}/${f}`);

	const f = open(`${DIR}/job.json`, 'w', 0600);

	f?.write(sprintf('%J', { action, started: time() }));
	f?.close();

	const cmd = join(' ', [CLI, ...map(args, T.sh_quote)]);

	system(`sh -c ${T.sh_quote(`${cmd} </dev/null >"$0/job.log" 2>&1 & echo $! >"$0/job.pid"; wait $!; echo $? >"$0/job.rc"; rm -f "$0/authkey"`)} ${T.sh_quote(DIR)} </dev/null >/dev/null 2>&1 &`);
}

/** Where the last status came from: 'localapi' (the socket) or 'cli'. */
let source = null;

/**
 * GET /localapi/v0/<name> over tailscaled's Unix socket (rpcd runs as root: full access): the body,
 * or null (no socket, no answer, not 200). Cheaper than starting the CLI on every poll.
 */
function localapi(name) {
	if (!access(`${ROOT}${T.SOCKET}`))
		return null;

	let S;

	try {
		S = require('socket');
	}
	catch (e) {
		return null;
	}

	const unix = S.AF_UNIX ?? 1;
	const s = S.create(unix, S.SOCK_STREAM);

	if (!s)
		return null;

	const tv = { sec: 2, usec: 0 };
	let raw = '';

	s.setopt(S.SOL_SOCKET, S.SO_RCVTIMEO, tv);
	s.setopt(S.SOL_SOCKET, S.SO_SNDTIMEO, tv);

	if (s.connect({ family: unix, path: `${ROOT}${T.SOCKET}` }) && s.send(T.localapi_request(name))) {
		// Connection: close, so the end of the answer is the end of the stream (4 MiB at most).
		const end = clock(true)[0] + 5;

		while (length(raw) < 4194304 && clock(true)[0] < end) {
			const data = s.recv(65536);

			if (!length(data))
				break;

			raw += data;
		}
	}

	s.close();

	const r = T.http_body(raw);

	return r?.status == 200 ? r.body : null;
}

function live() {
	let st = T.parse_status(localapi('status'));

	if (st) {
		source = 'localapi';
		return st;
	}

	source = 'cli';

	const r = run(`${CLI} status --json 2>/dev/null`);

	return T.parse_status(r[0]);
}

function prefs() {
	const p = T.parse_prefs(localapi('prefs'));

	if (p)
		return p;

	const r = run(`${CLI} debug prefs 2>/dev/null`);

	return r[1] == 0 ? T.parse_prefs(r[0]) : null;
}

function status_of(cfg) {
	const subnets = T.lan_subnets(cfg);
	const firewall = T.firewall_state(cfg);

	if (!installed())
		return { installed: false, enabled: false, running: false, ...T.stopped(), options: null,
			approved: { exit_node: false, lan_routes: false }, lan_subnets: subnets, firewall };

	const st = live();
	const p = st ? prefs() : null;
	const out = { installed: true, enabled: enabled(), running: st != null, ...(st ?? T.stopped()) };

	delete out.primary_routes;
	delete out.allowed_ips;

	if (st)
		out.source = source;
	out.options = p ? { exit_node: p.exit_node, lan_routes: p.lan_routes, accept_routes: p.accept_routes } : null;
	out.approved = T.approved(st, p);
	out.lan_subnets = subnets;
	out.firewall = firewall;

	const j = job();

	if (j?.alive)
		out.pending = j.action;
	else if (j?.rc != null && j.rc != 0 && j.action == 'login' && out.state == 'needs-login') {
		const lines = filter(split(j.log ?? '', '\n'), (l) => trim(l) != '');

		out.error = length(lines) ? substr(trim(lines[-1]), 0, 200) : `tailscale exited with ${j.rc}`;
	}

	// The login URL tailscale printed, while the daemon does not report one yet.
	if (out.auth_url == null && j?.alive && j.action == 'login' && out.state == 'needs-login') {
		const u = T.url_in_log(j.log);

		if (u)
			out.auth_url = u;
	}

	return out;
}

function reply_status(ctx) {
	configs(ctx, (cfg) => respond(ctx, status_of(cfg)));
}

function need_installed(ctx) {
	if (installed())
		return true;

	fail(ctx, 'not-found', 'tailscale is not installed', { package: 'not-found' });
	return false;
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_status(ctx) {
	reply_status(ctx);
}

function m_set_enabled(ctx, args) {
	if (type(args.enabled) != 'bool')
		return fail(ctx, 'invalid', 'enabled must be true or false', { enabled: 'required' });

	if (!need_installed(ctx))
		return;

	if (args.enabled) {
		system(`${INIT} enable >/dev/null 2>&1`);
		system(`${INIT} start >/dev/null 2>&1`);
	}
	else {
		stop_job();
		system(`${INIT} stop >/dev/null 2>&1`);
		system(`${INIT} disable >/dev/null 2>&1`);
	}

	reply_status(ctx);
}

function m_login(ctx, args) {
	const key = args.auth_key ?? '';

	if (key != '' && !T.is_auth_key(key))
		return fail(ctx, 'invalid', 'not a Tailscale auth key (tskey-…)', { auth_key: 'bad-value' });

	if (!need_installed(ctx))
		return;

	const st = live();

	if (st == null)
		return fail(ctx, 'conflict', 'Tailscale is not running: turn it on first', { enabled: 'required' });

	if (st.state == 'running')
		return fail(ctx, 'conflict', 'already signed in');

	if (st.state == 'stopped') {
		// Signed in, but turned off with `tailscale down`: up without flags brings it back.
		start_job('login', ['up', `--timeout=${LOGIN_TIMEOUT}`]);
		return reply_status(ctx);
	}

	// The router keeps its own DNS (dnsmasq): Tailscale must not rewrite /etc/resolv.conf.
	run(`${CLI} set --accept-dns=false >/dev/null 2>&1`);

	const login = ['login', `--timeout=${LOGIN_TIMEOUT}`];

	if (key != '') {
		stop_job();
		mkdir('/var/run/orbo', 0700);
		mkdir(DIR, 0700);

		const path = `${DIR}/authkey`;
		const f = open(path, 'w', 0600);

		if (!f)
			return fail(ctx, 'unknown', 'cannot write the auth key file');

		f.write(key);
		f.close();
		chmod(path, 0600);
		push(login, `--auth-key=file:${path}`);
	}
	else {
		// A login already waiting for the browser keeps its URL.
		const j = job();

		if (j?.alive && j.action == 'login')
			return reply_status(ctx);
	}

	start_job('login', login);
	reply_status(ctx);
}

function m_logout(ctx) {
	if (!need_installed(ctx))
		return;

	if (live() == null)
		return fail(ctx, 'conflict', 'Tailscale is not running: turn it on first', { enabled: 'required' });

	start_job('logout', ['logout']);
	reply_status(ctx);
}

function m_set_options(ctx, args) {
	const bad = T.options_issues(args);

	if (bad)
		return fail(ctx, 'invalid', 'invalid Tailscale options', bad);

	if (!need_installed(ctx))
		return;

	if (live() == null)
		return fail(ctx, 'conflict', 'Tailscale is not running: turn it on first', { enabled: 'required' });

	configs(ctx, (cfg) => {
		const cur = prefs();

		if (cur == null)
			return fail(ctx, 'unknown', 'cannot read the Tailscale settings (`tailscale debug prefs` failed)');

		const o = T.merged_options(cur, args);
		const subnets = T.lan_subnets(cfg);

		if (o.lan_routes && !length(subnets))
			return fail(ctx, 'invalid', 'no LAN subnet to advertise', { lan_routes: 'not-found' });

		// Routes over the LAN would take the router's own LAN traffic (and this UI) into the tunnel.
		if (args.accept_routes === true) {
			const clash = T.lan_overlap(live()?.peers, subnets);

			if (clash)
				return fail(ctx, 'invalid', `${clash.peer} shares ${clash.route}, which overlaps the home network ${clash.subnet}: using it would cut the router off from the LAN`, { accept_routes: 'overlaps-lan' });
		}

		const r = run(`${CLI} set ${join(' ', map(T.set_args(o, subnets), T.sh_quote))} 2>&1`);

		if (r[1] != 0) {
			const lines = filter(split(r[0] ?? '', '\n'), (l) => trim(l) != '');

			return fail(ctx, 'unknown', length(lines) ? substr(trim(lines[-1]), 0, 200) : `tailscale set exited with ${r[1]}`);
		}

		respond(ctx, status_of(cfg));
	});
}

function m_set_firewall(ctx, args) {
	if (type(args.enabled) != 'bool')
		return fail(ctx, 'invalid', 'enabled must be true or false', { enabled: 'required' });

	configs(ctx, (cfg) => {
		if (args.enabled && T.firewall_state(cfg) == 'custom')
			return fail(ctx, 'invalid', 'a firewall zone for Tailscale already exists (set up by hand): Orbo leaves it alone', { firewall: 'custom' });

		const ops = T.firewall_ops(cfg, args.enabled);
		const method = length(ops) ? 'stage' : 'status';
		const a = length(ops) ? { ops, label: T.LABEL, ubus_rpc_session: ctx.sid } : { ubus_rpc_session: ctx.sid };

		acall(ctx, 'orbo.apply', method, a, (rc, data) => {
			if (rc == UBUS_STATUS_OK)
				return respond(ctx, data);

			if (data?.error)
				return respond(ctx, data, rc);

			fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
		});
	});
}

return {
	'orbo.tailscale': {
		status: { args: {}, call: handler(m_status) },
		setEnabled: { args: { enabled: true }, call: handler(m_set_enabled) },
		login: { args: { auth_key: '' }, call: handler(m_login) },
		logout: { args: {}, call: handler(m_logout) },
		setOptions: { args: { exit_node: true, lan_routes: true, accept_routes: true }, call: handler(m_set_options) },
		setFirewall: { args: { enabled: true }, call: handler(m_set_firewall, true) },
	},
};
