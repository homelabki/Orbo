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
//   plan        main router: the channel plan across its access points (#356, orbo.chanplan): suggestions only
//   planLook    main router: looks around, and asks the access points to, for a new plan
//   planSend    main router: what the user chose to apply on one access point; it fetches it and applies it itself
//   updates     main router: the Orbo version of each access point, and the queue of updates (#394,
//               orbo.apupdate); access point: whether it lets the main router update it
//   updatesStart  main router: updates these access points, one at a time
//   updatesStop   main router: no other one after the one being updated
//   updatesAllow  access point: its switch, off until turned on here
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
import * as P from 'orbo.chanplan'; // channel plan (#356)
import * as A from 'orbo.apupdate'; // access point updates (#394)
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

// channel plan (#356)
const PLAN = getenv('ORBO_WIFIPLAN_FILE') ?? P.FILE;
const deferred = R.deferred('orbo.wifisync');
/** Looking around takes a few seconds per radio. */
const L = R.caller(connect, 60, attempt);

// access point updates (#394)
const QUEUE = getenv('ORBO_APUPDATE_FILE') ?? A.FILE;
const APK_DB = '/lib/apk/db/installed';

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

	const settings = S.settings_of(cfg, readfile), digest = S.digest_of(settings), now = time();

	out.peers = [];
	out.unsupported = S.unsupported(settings);
	out.ready = settings.n.lan != null;

	for (let id, p in s.peers ?? {})
		push(out.peers, S.peer_view(id, p, r.peers?.[id], digest, now));

	return out;
}

const m_status = () => view(configs());

/* ── channel plan (#356) ─────────────────────────────────────────────── */

const plan_state = () => P.state_of(F.load(PLAN));

function save_plan(s) {
	mkdir('/var/run/orbo', 0700);
	return F.save(PLAN, s);
}

function forget_plan(id) {
	const s = plan_state();

	if (s.reports[id] || s.orders[id]) {
		delete s.reports[id];
		delete s.orders[id];
		save_plan(s);
	}
}

/** Answers with the plan; `scan`: this router looks around first. */
function reply_plan(ctx, scan) {
	const s = plan_state(), now = time();

	// Nobody asked lately: nothing to compute.
	if (!s.ask || now - s.ask.at >= P.TTL)
		return R.respond(ctx, P.view(s, null, [], now));

	(scan ? L : C).acall(ctx, 'orbo.wifi', 'survey', { scan }, (rc, data) => {
		const cfg = configs(), r = run(), t = time(), peers = [];

		for (let id, p in store().peers ?? {}) {
			const seen = r.peers?.[id]?.at;

			push(peers, { id, name: p.name, away: seen == null || t - seen > S.AWAY });
		}

		R.respond(ctx, P.view(plan_state(), {
			name: U.opt(U.sections(cfg, 'system', 'system')[0], 'hostname') ?? 'OpenWrt',
			radios: rc == UBUS_STATUS_OK ? (data?.radios ?? []) : [],
		}, peers, t));
	});
}

const m_plan = (ctx) => reply_plan(ctx, false);

function m_plan_look(ctx) {
	if (is_client(configs()))
		return R.fail(ctx, 'invalid', 'the plan is made on the main router', { role: 'not-allowed' });

	const s = plan_state(), id = random_hex(8);

	if (!id)
		return R.fail(ctx, 'unknown', 'no random bytes');

	P.ask(s, id, time());

	if (!save_plan(s))
		return R.fail(ctx, 'unknown', `cannot write ${PLAN}`);

	reply_plan(ctx, true);
}

function m_plan_send(ctx, args) {
	if (type(args.id) != 'string' || store().peers?.[args.id] == null)
		return R.fail(ctx, 'not-found', 'no such access point', { id: 'not-found' });

	const s = plan_state(), report = s.reports[args.id];
	const bad = report ? P.problem(args.radios, report.radios) : 'no-report';

	if (bad)
		return R.fail(ctx, 'invalid', 'nothing was sent', { radios: bad });

	const id = random_hex(8);

	if (!id)
		return R.fail(ctx, 'unknown', 'no random bytes');

	s.orders[args.id] = { id, at: time(), radios: P.order_of(args.radios) };

	if (!save_plan(s))
		return R.fail(ctx, 'unknown', `cannot write ${PLAN}`);

	reply_plan(ctx, false);
}

/* ── access point updates (#394) ─────────────────────────────────────── */

/** The queue as of now: a turn that lasted too long is seen here, whoever asks. */
function queue_now() {
	const q = F.load(QUEUE);

	if (A.settle(q, time()))
		F.save(QUEUE, q);

	return q;
}

function updates_view(cfg) {
	const s = store();
	const out = { role: is_client(cfg) ? 'follower' : 'main', version: A.installed(readfile(APK_DB)) };

	if (out.role == 'follower') {
		if (s.link)
			out.link = { main: s.link.name ?? s.link.address, allowed: s.link.updates === true };

		return out;
	}

	const r = run(), q = queue_now(), now = time();

	out.peers = [];

	for (let id, p in s.peers ?? {}) {
		const seen = r.peers?.[id];
		const x = { id, name: p.name, updates: A.readiness(seen), away: seen?.at == null || now - seen.at > S.AWAY };

		if (seen?.orbo) {
			x.version = seen.orbo;
			x.behind = out.version != null && A.compare(seen.orbo, out.version) < 0;
		}

		push(out.peers, x);
	}

	if (q)
		out.queue = A.view(q);

	return out;
}

const m_updates = () => updates_view(configs());

function m_updates_start(req, args) {
	const cfg = configs(), v = updates_view(cfg);

	if (v.role != 'main')
		return R.fail(req, 'invalid', 'access points are updated from the main router', { role: 'not-allowed' });

	if (!v.version)
		return R.fail(req, 'unknown', 'Orbo is not in the package database here');

	const peers = {};

	for (let p in v.peers)
		peers[p.id] = { name: p.name, ready: p.updates, away: p.away };

	const bad = A.start_errors(args.ids, peers);

	if (bad)
		return R.fail(req, 'invalid', 'nothing was started', bad);

	if (v.queue?.state in ['running', 'stopping'])
		return R.fail(req, 'conflict', 'access points are being updated');

	const list = map(args.ids, (id) => ({ id, name: peers[id].name, order: random_hex(8) }));

	if (length(filter(list, (p) => !p.order)))
		return R.fail(req, 'unknown', 'no random bytes');

	const q = A.start(list, v.version, time());

	A.settle(q, time());

	if (!F.save(QUEUE, q))
		return R.fail(req, 'unknown', `cannot write ${QUEUE}`);

	return updates_view(cfg);
}

function m_updates_stop(req) {
	const q = queue_now();

	if (!q || q.end)
		return R.fail(req, 'not-found', 'no access point is being updated');

	q.cancel = true;
	A.settle(q, time());

	if (!F.save(QUEUE, q))
		return R.fail(req, 'unknown', `cannot write ${QUEUE}`);

	return updates_view(configs());
}

function m_updates_allow(req, args) {
	const cfg = configs(), s = store();

	if (type(args.enabled) != 'bool')
		return R.fail(req, 'invalid', 'enabled must be true or false', { enabled: 'bad-value' });

	if (!is_client(cfg) || !s.link)
		return R.fail(req, 'not-found', 'this router follows no other one');

	if (args.enabled)
		s.link.updates = true;
	else
		delete s.link.updates;

	if (!F.save(FILE, s))
		return R.fail(req, 'unknown', `cannot write ${FILE}`);

	return updates_view(cfg);
}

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
	forget_plan(args.id);

	// access point updates (#394)
	const q = F.load(QUEUE);

	if (A.forget(q, args.id, time()))
		F.save(QUEUE, q);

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

			let believed = false; // access point updates (#394)

			const reply = S.answer(p.key, body, r.peers[args.id], S.settings_of(configs(), readfile), rc != UBUS_STATUS_NO_DATA, time(), token,
				(b) => {
					believed = true;

					if (b.devices)
						save_devices(args.id, p.name, b.devices);

					// channel plan (#356)
					if (b.report || b.order) {
						const s = plan_state();

						if (P.heard_from(s, args.id, b, time()))
							save_plan(s);
					}
				});

			// channel plan (#356): not while a change waits for Keep here.
			if (!reply.wait)
				for (let k, v in P.to_send(plan_state(), args.id, time()))
					reply[k] = v;

			// access point updates (#394): `up` says that this Orbo reads the version. An order goes only to the
			// access point whose turn it is, never for a replayed request.
			const q = queue_now(), said = A.clean(body.update);

			reply.up = {};

			if (believed) {
				A.note(r.peers[args.id], said, body.devices != null);

				const told = A.heard(q, args.id, said, time());
				const order = reply.wait ? [null, false] : A.to_send(q, args.id, time());

				if (order[0])
					reply.up.id = order[0];

				if (told || order[1])
					F.save(QUEUE, q);
			}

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
		// channel plan (#356)
		plan: { args: {}, call: deferred(m_plan) },
		planLook: { args: {}, call: deferred(m_plan_look) },
		planSend: { args: { id: '', radios: [] }, call: deferred(m_plan_send) },
		// access point updates (#394)
		updates: { args: {}, call: plain(m_updates) },
		updatesStart: { args: { ids: [] }, call: plain(m_updates_start) },
		updatesStop: { args: {}, call: plain(m_updates_stop) },
		updatesAllow: { args: { enabled: false }, call: plain(m_updates_allow) },
		pull: { args: { id: '', nonce: '', body: '', data: '', mac: '' }, call: m_pull },
	},
};
