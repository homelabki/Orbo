// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.mesh`, mesh node join and pairing (#30, docs/api.md).
//
// Main router: `createPairing` makes a one-time 6-digit code (from /dev/urandom, 600 s) kept in
// /var/run/orbo/pairing.json (0600) and stages the 802.11s backhaul through `orbo.apply` when the
// router has none yet. A node presents the code with `pair`, the only method granted to rpcd's
// unauthenticated session (router/acl/orbo-mesh-pair.json): single use, 5 wrong codes cancel the
// pairing, one try per 2 s, constant-time compare. It answers the mesh id and key, the Wi-Fi
// networks and the roaming settings.
//
// Node: `scan` lists Orbo meshes in range, `join` calls `pair` on the main router over HTTPS
// (uclient-fetch to <address>:8889/ubus) and keeps what it gets in /var/run/orbo/mesh-join.json
// (0600) for `orbo.wizard stage`. Nothing is staged by `join`.
//
// rpcd's own objects (`uci`, `iwinfo`, `orbo.apply`) are called asynchronously (conn.defer), see
// orbo-apply.uc. Codes, keys and passwords are never logged.

'use strict';

import { open, readfile, rename, mkdir, unlink, popen } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as M from 'orbo.mesh';

const ROOT = getenv('ORBO_ROOT') ?? '';
const STATE_DIR = getenv('ORBO_STATE_DIR') ?? '/var/run/orbo';
const PAIRING_FILE = `${STATE_DIR}/pairing.json`;
const JOIN_FILE = `${STATE_DIR}/mesh-join.json`;
const REQUEST_FILE = `${STATE_DIR}/pair-request.json`;
const APK_DBS = [`${ROOT}/lib/apk/db/installed`, `${ROOT}/usr/lib/apk/db/installed`];
const FETCH = '/bin/uclient-fetch';
const FETCH_TIMEOUT = 8;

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

function mono() {
	return clock(true)[0];
}

/* ── request plumbing (as in orbo-apply.uc) ──────────────────────────── */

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

function report(ctx, e) {
	// The exception text only: never the arguments (they may hold a pairing code).
	warn(`orbo.mesh: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
	fail(ctx, 'unknown', `${e}`);
}

function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		report(ctx, e);
	}
}

/** Asynchronous call to an rpcd object; cb(rc, data) runs exactly once. */
function ocall(ctx, object, method, args, cb) {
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

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		try {
			fn(ctx, req.args ?? {});
		}
		catch (e) {
			report(ctx, e);
		}

		return ctx.done ? null : req.defer();
	};
}

function need_session(ctx) {
	if (ctx.sid)
		return true;

	fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });
	return false;
}

/* ── files ───────────────────────────────────────────────────────────── */

function read_json(path) {
	try {
		const v = json(readfile(path) ?? 'null');

		return type(v) == 'object' ? v : null;
	}
	catch (e) {
		return null;
	}
}

/** Writes through a 0600 temporary file and a rename, so readers never see half a file. */
function write_private(path, text) {
	mkdir(STATE_DIR, 0700);

	const tmp = `${path}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(text);
	f.close();

	return rename(tmp, path);
}

function load_pairing() {
	const p = read_json(PAIRING_FILE);

	return p && M.normalize_code(p.code) != null && type(p.t0) in ['int', 'double'] ? p : null;
}

function save_pairing(p) {
	if (p == null)
		return unlink(PAIRING_FILE);

	return write_private(PAIRING_FILE, sprintf('%J', p));
}

/** `n` bytes from the kernel's CSPRNG. */
function random_bytes(n) {
	const b = readfile('/dev/urandom', n);

	if (b == null || length(b) < n)
		die('cannot read /dev/urandom');

	return substr(b, 0, n);
}

function random_code() {
	for (let i = 0; i < 8; i++) {
		const c = M.code_from(random_bytes(24));

		if (c != null)
			return c;
	}

	die('no random code');
}

function random_key() {
	for (let i = 0; i < 8; i++) {
		const k = M.token_from(random_bytes(64), M.KEY_LEN);

		if (k != null)
			return k;
	}

	die('no random key');
}

/* ── router facts ────────────────────────────────────────────────────── */

function mesh_supported() {
	for (let db in APK_DBS)
		if (M.has_mesh_support(readfile(db)))
			return true;

	return false;
}

function hostname() {
	let h = null;

	cursor().foreach('system', 'system', (s) => { h ??= s.hostname; });

	return h ?? 'OpenWrt';
}

function call_or_null(object, method, args) {
	try {
		return bus().call(object, method, args ?? {});
	}
	catch (e) {
		return null;
	}
}

/** What the node tells the main router about itself (shown under "Paired"). */
function node_info() {
	const board = call_or_null('system', 'board');
	let mac = null;

	for (let dev in ['br-lan', 'eth0', 'lan1'])
		mac ??= trim(readfile(`/sys/class/net/${dev}/address`) ?? '') || null;

	const n = { hostname: board?.hostname ?? hostname(), mac: mac ?? '00:00:00:00:00:00' };

	if (board?.model)
		n.model = board.model;

	return n;
}

/* ── main router: pairing ────────────────────────────────────────────── */

function m_create(ctx) {
	if (!need_session(ctx))
		return;

	if (!mesh_supported())
		return fail(ctx, 'not-found', 'wpad-mesh is not installed', { feature: 'mesh' });

	// The caller's view of `wireless` (committed + staged), so a backhaul staged earlier is reused.
	ocall(ctx, 'uci', 'get', { config: 'wireless', ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', 'no access to wireless');

		const wireless = rc == UBUS_STATUS_OK ? (data?.values ?? {}) : {};
		const found = M.find_mesh(wireless);
		const mesh = found ?? { mesh_id: M.mesh_id_for(hostname(), substr(M.hex_of(random_bytes(2)), 0, 4)), key: random_key() };
		const ops = found ? [] : M.mesh_ops(wireless, mesh);

		const finish = () => {
			const p = M.new_pairing(random_code(), time(), mono(), mesh);

			if (!save_pairing(p))
				return fail(ctx, 'unknown', `cannot write ${PAIRING_FILE}`);

			respond(ctx, M.view(p, mono()));
		};

		if (!length(ops))
			return finish();

		ocall(ctx, 'orbo.apply', 'stage', { ops, label: M.LABEL, ubus_rpc_session: ctx.sid }, (rc, res) => {
			if (rc != UBUS_STATUS_OK) {
				const e = res?.error;

				return fail(ctx, e?.kind ?? 'unknown', e?.message ?? `orbo.apply stage failed (ubus status ${rc})`, e?.fields);
			}

			finish();
		});
	});
}

function m_pairing(ctx) {
	const p = load_pairing();

	if (!p)
		return fail(ctx, 'not-found', 'no pairing code');

	respond(ctx, M.view(p, mono()));
}

function m_cancel(ctx) {
	save_pairing(null);
	respond(ctx, {});
}

/**
 * The node's call (unauthenticated session). Always one answer per attempt; errors carry only
 * `invalid` fields (code rejected/expired, mesh id not found), never which digit was wrong.
 */
function m_pair(ctx, args) {
	const now = mono();
	const r = M.attempt(load_pairing(), args, now);

	if (r.result != 'bad-value')
		save_pairing(r.pairing);

	if (r.result != 'ok') {
		if (r.result == 'rejected')
			warn(r.pairing ? 'orbo.mesh: wrong pairing code\n' : 'orbo.mesh: pairing refused (no code or locked out)\n');

		return fail(ctx, 'invalid', 'pairing refused', M.attempt_fields(r.result));
	}

	warn(`orbo.mesh: node ${r.pairing.node.hostname} paired\n`);

	const c = cursor();

	respond(ctx, M.pair_payload(r.pairing, { wireless: c.get_all('wireless') ?? {}, usteer: c.get_all('usteer') ?? {} }, hostname()));
}

/* ── node: scan and join ─────────────────────────────────────────────── */

function m_scan(ctx) {
	const radios = [];

	cursor().foreach('wireless', 'wifi-device', (s) => { push(radios, s['.name']); });

	const scans = [];

	function next(i) {
		if (i >= length(radios))
			return respond(ctx, { results: M.scan_results(scans) });

		ocall(ctx, 'iwinfo', 'scan', { device: radios[i] }, (rc, data) => {
			if (rc == UBUS_STATUS_OK)
				push(scans, data?.results ?? []);

			next(i + 1);
		});
	}

	next(0);
}

/** One `pair` call to the main router at `address` (validated IPv4); its reply text or null. */
function fetch_pair(address, body) {
	if (!write_private(REQUEST_FILE, body))
		return null;

	// The code travels in a 0600 file, never on a command line; TLS to the self-signed certificate.
	const p = popen(`${FETCH} -q -T ${FETCH_TIMEOUT} -O - --no-check-certificate --header 'Content-Type: application/json' --post-file ${REQUEST_FILE} 'https://${address}:${M.PAIR_PORT}/ubus' 2>/dev/null`, 'r');
	let out = null;

	if (p) {
		out = p.read('all');
		p.close();
	}

	unlink(REQUEST_FILE);
	return out;
}

function m_join(ctx, args) {
	const v = M.join_args(args);

	if (v[1])
		return fail(ctx, 'invalid', 'invalid join', v[1]);

	const a = v[0];
	const addrs = M.candidates(call_or_null('network.interface', 'dump'), a.address);

	if (!length(addrs))
		return fail(ctx, 'invalid', 'no route to a main router', { mesh_id: 'not-found' });

	const body = M.pair_request(a.mesh_id, a.code, node_info());
	let refused = null;

	for (let addr in addrs) {
		const r = M.parse_pair_reply(fetch_pair(addr, body));

		if (r == null)
			continue;

		if (r.fields) {
			refused ??= r.fields;

			// A refusal from the right mesh is final: another address cannot accept the same code.
			if (r.fields.mesh_id == null)
				break;

			continue;
		}

		const rec = M.join_record(r.ok, addr, M.hex_of(random_bytes(16)), time());

		if (!write_private(JOIN_FILE, sprintf('%J', rec)))
			return fail(ctx, 'unknown', `cannot write ${JOIN_FILE}`);

		return respond(ctx, M.join_view(rec));
	}

	if (refused)
		return fail(ctx, 'invalid', refused.mesh_id ? 'mesh not found' : 'pairing refused', refused);

	fail(ctx, 'timeout', 'the main router did not answer');
}

return {
	'orbo.mesh': {
		createPairing: { args: {}, call: handler(m_create) },
		pairing: { args: {}, call: handler(m_pairing) },
		cancelPairing: { args: {}, call: handler(m_cancel) },
		scan: { args: {}, call: handler(m_scan) },
		join: { args: { mesh_id: '', code: '', backhaul: '', address: '' }, call: handler(m_join) },
		// Granted to rpcd's unauthenticated session only (router/acl/orbo-mesh-pair.json).
		pair: { args: { mesh_id: '', code: '', node: {} }, call: handler(m_pair) },
	},
};
