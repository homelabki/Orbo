// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wifisync` (#354, docs/api.md): access points and satellites follow
// the main router's Wi-Fi settings.
//
//   status      main router: the access points that follow it and whether they are up to date;
//               access point: the main router it follows and how the last sync went
//   addPeer     main router: a new access point and its code (shown once: it holds its key)
//   removePeer  main router: forgets an access point; its key stops working
//   join        access point: follows the main router of this code
//   leave       access point: stops following, keeps its Wi-Fi as it is
//   syncNow     access point: asks the main router now (the cron job does once a minute)
//   pull        main router, open to rpcd's `unauthenticated` group: what an access point asks, with its key
//
// Messages, keys and op generators in router/lib/orbo/wifisync.uc; the access point's cron job is
// router/libexec/orbo-wifisync. The keys are in /etc/orbo/wifisync.json (0600), never in UCI or a reply.

'use strict';

import { readfile, open, rename, mkdir, stat, rmdir, popen, unlink } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as S from 'orbo.wifisync';
import { DIR as QUALITY_DIR } from 'orbo.wifiquality'; // Wi-Fi quality (#355)
import * as U from 'orbo.uciops';
import { is_client } from 'orbo.mesh';
import { listen_ports } from 'orbo.safeapply';
import { files } from 'orbo.files';
import * as R from 'orbo.rpc';

const FILE = getenv('ORBO_WIFISYNC_FILE') ?? S.FILE;
const RUN = getenv('ORBO_WIFISYNC_RUN') ?? S.RUN;
const RUNNER = '/usr/libexec/orbo-wifisync';

/** Never a real session: `uci confirm` with it says whether any change waits for Keep (as orbo-apply.uc). */
const PROBE_SID = 'orbo-wifisync-probe';

const F = files({ readfile, open, rename, mkdir, stat, rmdir, popen });
const plain = R.guard('orbo.wifisync');
const attempt = R.attempt('orbo.wifisync');
const C = R.caller(connect, 10, attempt);

const store = () => F.load(FILE) ?? {};
const run = () => F.load(RUN) ?? {};

function save_run(r) {
	mkdir('/var/run/orbo', 0700);
	return F.save(RUN, r);
}

/** `n` random bytes as hex. Null when there are none: a key is never made of anything else. */
function random_hex(n) {
	const raw = substr(readfile('/dev/urandom', n) ?? '', 0, n);

	return length(raw) == n ? hexenc(raw) : null;
}

function configs() {
	const c = cursor(), cfg = {};

	for (let n in ['network', 'wireless', 'orbo', 'system'])
		cfg[n] = c.get_all(n) ?? {};

	return cfg;
}

function sync_now() {
	system(`${RUNNER} tick now </dev/null >/dev/null 2>&1 &`);
}

/** Wi-Fi quality (#355): an access point's devices, for the sampler (router/libexec/orbo-wifiquality). */
const devices_file = (id) => `${getenv('ORBO_WIFIQUALITY_DIR') ?? QUALITY_DIR}/ap-${id}.json`;

function save_devices(id, name, devices) {
	mkdir('/tmp/orbo', 0700);
	mkdir(getenv('ORBO_WIFIQUALITY_DIR') ?? QUALITY_DIR, 0700);
	F.save(devices_file(id), { name, at: time(), devices });
}

/* ── the two sides' status ───────────────────────────────────────────── */

function view(cfg) {
	const s = store(), r = run();
	const out = { role: is_client(cfg) ? 'follower' : 'main' };

	if (out.role == 'follower') {
		if (s.link)
			out.link = S.link_view(s.link, r.link);

		return out;
	}

	const settings = S.settings_of(cfg), digest = S.digest_of(settings), now = time();

	out.peers = [];
	out.unsupported = S.unsupported(settings);
	out.ready = settings.n.lan != null;

	for (let id, p in s.peers ?? {})
		push(out.peers, S.peer_view(id, p, r.peers?.[id], digest, now));

	return out;
}

const m_status = () => view(configs());

/* ── main router ─────────────────────────────────────────────────────── */

function m_add(req, args) {
	const cfg = configs(), s = store();
	const bad = S.add_errors(cfg, s, args.name);

	if (bad)
		return R.fail(req, 'invalid', 'no access point was added', bad);

	const lan = U.iface_cidr(cfg.network?.lan);
	const id = random_hex(8), key = random_hex(32);

	if (!lan || !id || !key)
		return R.fail(req, 'unknown', !lan ? 'the LAN has no address' : 'no random bytes');

	const c = cursor();

	s.peers ??= {};
	s.peers[id] = { name: S.clean_name(args.name), key, added: time() };

	if (!F.save(FILE, s))
		return R.fail(req, 'unknown', `cannot write ${FILE}`);

	const code = S.encode_code({
		id, key,
		address: lan.address,
		http: listen_ports(c.get('uhttpd', 'orbo', 'listen_http'))[0],
		https: listen_ports(c.get('uhttpd', 'orbo', 'listen_https'))[0],
		name: U.opt(U.sections(cfg, 'system', 'system')[0], 'hostname') ?? 'OpenWrt',
	});

	return { id, code, status: view(cfg) };
}

function m_remove(req, args) {
	const s = store();

	if (type(args.id) != 'string' || s.peers?.[args.id] == null)
		return R.fail(req, 'not-found', 'no such access point', { id: 'not-found' });

	delete s.peers[args.id];

	if (!F.save(FILE, s))
		return R.fail(req, 'unknown', `cannot write ${FILE}`);

	unlink(devices_file(args.id));

	const r = run();

	if (r.peers?.[args.id]) {
		delete r.peers[args.id];
		save_run(r);
	}

	return view(configs());
}

/**
 * Open to everybody on the LAN: an unknown id, a bad mac and a malformed request get the same refusal,
 * and nothing is written for them.
 */
function m_pull(req) {
	const ctx = { req, done: false };
	const args = req.args ?? {};

	attempt(ctx, () => {
		const p = type(args.id) == 'string' ? store().peers?.[args.id] : null;
		const body = p ? S.open_request(p.key, args) : null;

		if (!body)
			return R.fail(ctx, 'permission-denied', 'refused');

		// A change waiting for Keep (Orbo's or LuCI's) may still be undone: it is not sent.
		C.acall(ctx, 'uci', 'confirm', { ubus_rpc_session: PROBE_SID }, (rc) => {
			const nonce = random_hex(16), token = random_hex(16);

			if (!nonce || !token)
				return R.fail(ctx, 'unknown', 'no random bytes');

			const r = run();

			r.peers ??= {};
			r.peers[args.id] ??= {};

			const reply = S.answer(p.key, body, r.peers[args.id], S.settings_of(configs()), rc != UBUS_STATUS_NO_DATA, time(), token,
				(b) => { if (b.devices) save_devices(args.id, p.name, b.devices); });

			save_run(r);
			R.respond(ctx, S.seal_reply(p.key, args, nonce, reply));
		});
	});

	return ctx.done ? null : req.defer();
}

/* ── access point ────────────────────────────────────────────────────── */

function m_join(req, args) {
	const cfg = configs();
	const bad = S.join_errors(cfg, args.code);

	if (bad)
		return R.fail(req, 'invalid', 'nothing was changed', bad);

	const s = store();

	s.link = S.decode_code(args.code);

	if (!F.save(FILE, s))
		return R.fail(req, 'unknown', `cannot write ${FILE}`);

	const r = run();

	r.link = {};
	save_run(r);
	sync_now();

	return view(cfg);
}

function m_leave(req) {
	const s = store();

	delete s.link;

	if (!F.save(FILE, s))
		return R.fail(req, 'unknown', `cannot write ${FILE}`);

	const r = run();

	delete r.link;
	save_run(r);

	return view(configs());
}

function m_sync_now(req) {
	const cfg = configs();

	if (!is_client(cfg) || !store().link)
		return R.fail(req, 'not-found', 'this router follows no other one');

	sync_now();

	return view(cfg);
}

return {
	'orbo.wifisync': {
		status: { args: {}, call: plain(m_status) },
		addPeer: { args: { name: '' }, call: plain(m_add) },
		removePeer: { args: { id: '' }, call: plain(m_remove) },
		join: { args: { code: '' }, call: plain(m_join) },
		leave: { args: {}, call: plain(m_leave) },
		syncNow: { args: {}, call: plain(m_sync_now) },
		pull: { args: { id: '', nonce: '', body: '', data: '', mac: '' }, call: m_pull },
	},
};
