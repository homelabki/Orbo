// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wizard`, the setup wizard (docs/api.md › orbo.wizard, #35).
//
// `validate` checks a WizardPlan and previews its UCI changes without touching any session delta.
// `stage` validates fully first, then hands ONE change set ("Setup wizard") to `orbo.apply`
// (discard → stage), so the plan goes through safe apply like any other change: nothing is
// written before `orbo.apply apply`, and a failure leaves nothing staged. The root password and
// SSH settings are not UCI: `stage` holds them in /var/run/orbo/wizard.json (0600, RAM) and
// `finish` writes them only after the change set was kept.
//
// rpcd serves `uci` and the other ucode plugins (`orbo.apply`) from its own process and event
// loop, so those are called asynchronously (conn.defer). netifd's `network.wireless` is a
// different daemon and is called synchronously.

'use strict';

import { open, readfile, rename, mkdir, unlink, popen, access, writefile, lsdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as L from 'orbo.safeapply';
import * as U from 'orbo.uciops';
import * as P from 'orbo.ports';
import * as W from 'orbo.wizard';
import { ZONES } from 'orbo.zoneinfo';
import * as M from 'orbo.mesh';	// mesh (#250)

const STATE_DIR = getenv('ORBO_STATE_DIR') ?? '/var/run/orbo';
const HELD_FILE = `${STATE_DIR}/wizard.json`;
const RESTORE_DIR = `${STATE_DIR}/restore`;
const ROOT = getenv('ORBO_ROOT') ?? '';

const AUTHORIZED_KEYS = `${ROOT}/etc/dropbear/authorized_keys`;
const RESTORE_MAX = 512 * 1024;
// system (#66): chunked uploads (router/ucode/orbo-system.uc)
const UPLOAD_DIR = getenv('ORBO_SYSTEM_DIR') ?? '/tmp/orbo/system';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'timeout': UBUS_STATUS_TIMEOUT,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

/** In-flight stage/finish/restore of this plugin, or null. One at a time. */
let busy = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (as in orbo-apply.uc) ──────────────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	if (ctx.owns_busy)
		busy = null;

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
	warn(`orbo.wizard: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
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

/** Asynchronous call to an rpcd object (`orbo.apply`); cb(rc, data) runs exactly once. */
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

function apply(ctx, method, args, cb) {
	ocall(ctx, 'orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: ctx.sid }, cb);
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

/** Marks this request as the one in flight; its reply (success or error) ends it. */
function claim(ctx, what) {
	busy = what;
	ctx.owns_busy = true;
}

function need_session(ctx) {
	if (ctx.sid)
		return true;

	fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });
	return false;
}

/** Error from `orbo.apply` passed on: its kind and message, fields mapped by `map_fields`. */
function fail_apply(ctx, method, rc, data, map_fields) {
	const e = data?.error;

	if (type(e) == 'object' && e.kind)
		return fail(ctx, e.kind, e.message ?? `orbo.apply ${method} failed`, map_fields ? map_fields(e.fields) : e.fields);

	const kind = {
		[UBUS_STATUS_INVALID_ARGUMENT]: 'invalid',
		[UBUS_STATUS_NOT_FOUND]: 'not-found',
		[UBUS_STATUS_PERMISSION_DENIED]: 'permission-denied',
		[UBUS_STATUS_TIMEOUT]: 'timeout',
	}[rc] ?? 'unknown';

	fail(ctx, kind, `orbo.apply ${method} failed (ubus status ${rc})`);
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
	const tmp = `${path}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(text);
	f.close();

	return rename(tmp, path);
}

function held() {
	return read_json(HELD_FILE);
}

function save_held(h) {
	mkdir(STATE_DIR, 0700);
	return write_private(HELD_FILE, sprintf('%J', h));
}

function drop_held() {
	unlink(HELD_FILE);
}

/* ── router facts ────────────────────────────────────────────────────── */

function snapshot() {
	const c = cursor(), cfg = {};

	for (let name in W.CONFIGS)
		cfg[name] = c.get_all(name) ?? {};

	// dns (#56): read for `lan.dns.mode = encrypted` (the DoH instances); not part of a backup restore.
	cfg['https-dns-proxy'] = c.get_all('https-dns-proxy') ?? {};

	return cfg;
}

function board_ports() {
	return P.board_ports(read_json(`${ROOT}/etc/board.json`));
}

function has_password() {
	return W.password_set(readfile(`${ROOT}/etc/shadow`));
}

function ui_port() {
	const p = L.listen_ports(cursor().get('uhttpd', 'orbo', 'listen_http'));

	return p[0] ?? W.UI_PORT;
}

/** The browser's port ("You are here", orbo.ports #25), null when unsure. */
function request_port(ports) {
	const c = cursor();
	const listen = [...L.listen_ports(c.get('uhttpd', 'orbo', 'listen_http')), ...L.listen_ports(c.get('uhttpd', 'orbo', 'listen_https'))];

	return P.live(ports, readfile, lsdir, length(listen) ? listen : [8888, 8889]).here;
}

/**
 * The wiphy of a `wifi-device` section: its `phy` option, else the one under /sys/devices/<path>/ieee80211
 * (`path` may end in `+N`, the N-th phy of a device). Not `iwinfo phyname`: a synchronous call to rpcd's
 * own objects from a plugin deadlocks.
 */
function phy_of(s) {
	if (type(s?.phy) == 'string')
		return s.phy;

	const m = type(s?.path) == 'string' ? match(s.path, /^([^+]+)(\+([0-9]+))?$/) : null;

	if (!m || index(m[1], '..') >= 0)
		return null;

	return sort(lsdir(`${ROOT}/sys/devices/${m[1]}/ieee80211`) ?? [])[+(m[3] ?? 0)];
}

/**
 * Radios that can (true) or cannot (false) join an upstream Wi-Fi and serve an access point at once:
 * { radio0: true }. From nl80211 (ucode-mod-nl80211, which the wifi scripts need), else `iw phy <phy> info`;
 * a radio is left out when neither answers.
 */
function radio_caps(radios, wireless) {
	const out = {};
	let wiphys = null;

	try {
		const nl = require('nl80211');

		wiphys = nl.request(nl.const.NL80211_CMD_GET_WIPHY, nl.const.NLM_F_DUMP, { split_wiphy_dump: true });
	}
	catch (e) {
		wiphys = null;
	}

	for (let r in radios) {
		let phy = null, v = null;

		phy = phy_of(wireless?.[r.radio]);

		if (type(phy) != 'string' || !match(phy, /^[A-Za-z0-9_.-]+$/))
			continue;

		for (let w in (type(wiphys) == 'array' ? wiphys : []))
			if (w?.wiphy_name == phy)
				v = W.ap_sta_of_combos(w.interface_combinations);

		if (v == null) {
			const p = popen(`iw phy ${phy} info 2>/dev/null`, 'r');

			if (p) {
				v = W.ap_sta_of_iw(p.read('all'));
				p.close();
			}
		}

		if (v != null)
			out[r.radio] = v;
	}

	return out;
}

/** bridge mode (#232): the Wi-Fi uplink's address now ({ address, mask }), from netifd (its own daemon). */
function wwan_address() {
	let dump = null;

	try {
		dump = bus().call('network.interface', 'dump', {});
	}
	catch (e) {
		dump = null;
	}

	for (let i in dump?.interface ?? [])
		if (i?.interface == 'wwan' && i.up && i['ipv4-address']?.[0]?.address)
			return { address: i['ipv4-address'][0].address, mask: i['ipv4-address'][0].mask ?? 32 };

	return null;
}

/** mesh (#250): exit status of `<bin> -v<feature>` (true 0, false 1, null without the binary). */
function probe(bin, feature) {
	if (!access(`${ROOT}${bin}`))
		return null;

	const p = popen(`${bin} -v${feature} >/dev/null 2>&1`, 'r');

	if (!p)
		return null;

	p.read('all');

	const rc = p.close();

	return rc == 0 ? true : rc == 1 ? false : null;
}

/** mesh (#250): what the installed wpad can do (as orbo.mesh status), for satellite plans. */
function wpad_features() {
	const w = M.wpad_of(M.installed_names(readfile(`${ROOT}/lib/apk/db/installed`)));

	return M.features_of(w, { ft: probe('/usr/sbin/hostapd', '11r'), mesh: probe('/usr/sbin/wpa_supplicant', 'mesh') });
}

function plan_ctx() {
	const ports = board_ports();
	const cfg = snapshot();

	return {
		cfg,
		// Radios that cannot be the upstream Wi-Fi and an access point at once (wizard: `wwan-radio`).
		ap_sta: radio_caps(W.radios_of(cfg), cfg?.wireless),
		ports,
		password_set: has_password(),
		zones: ZONES,
		request_port: request_port(ports),
		// 4G modems are detected by orbo.wan (#28); none until then.
		modems: [],
		doh: !!access(`${ROOT}/etc/init.d/https-dns-proxy`),
		// bridge mode (#232)
		relayd: !!access(`${ROOT}/usr/sbin/relayd`),
		wwan: wwan_address(),
		ui_port: ui_port(),
		// mesh (#250): the driver's own mesh support is checked on the Wi-Fi screen (orbo.mesh status).
		mesh: { wpad: wpad_features(), radios: [] },
	};
}

function ssh_settings() {
	const keys_ = [];

	for (let line in split(readfile(AUTHORIZED_KEYS) ?? '', '\n')) {
		line = trim(line);

		if (length(line) && substr(line, 0, 1) != '#')
			push(keys_, line);
	}

	let key_only = false;

	cursor().foreach('dropbear', 'dropbear', (s) => {
		if (s.PasswordAuth in ['off', '0'])
			key_only = true;
	});

	return { key_only, keys: keys_ };
}

function wizard_status() {
	let ws = null;

	try {
		ws = bus().call('network.wireless', 'status', {});
	}
	catch (e) {
		ws = null;
	}

	const c = cursor();
	const main = c.get_all('orbo', 'main');
	const wireless = c.get_all('wireless') ?? {};
	const radios = W.status_radios(ws, { wireless }, radio_caps(W.status_radios(ws, { wireless }), wireless));
	const pw = has_password();
	const s = {
		configured: W.configured(main, pw),
		password_set: pw,
		steps: W.steps_of(radios),
		radios,
		pending: held() != null,
	};

	if (main?.finished_at != null && +main.finished_at > 0)
		s.finished_at = +main.finished_at;

	return s;
}

/* ── validation ──────────────────────────────────────────────────────── */

/** safeapply's checks on our ops (in chunks of MAX_OPS), as WizardIssues on UCI keys. */
function op_issues(ops, cfg) {
	const out = [];

	for (let i = 0; i < length(ops); i += L.MAX_OPS) {
		const chunk = slice(ops, i, i + L.MAX_OPS);
		const bad = L.validate_ops(chunk, W.LABEL);

		for (let k, code in W.op_fields(chunk, bad))
			push(out, W.uci_issue(k, code));
	}

	if (!length(out)) {
		const bad = L.validate_against(ops, U.existing_of(cfg, L.configs_of(ops)));

		for (let k, code in W.op_fields(ops, bad))
			push(out, W.uci_issue(k, code));
	}

	return out;
}

/** { validation: WizardValidation, ops } for a plan object. */
function check_plan(plan, ctx) {
	const r = W.validate_plan(plan, ctx);
	const v = { valid: !length(r.errors), errors: r.errors, warnings: r.warnings, changes: [] };

	if (!v.valid)
		return { validation: v, ops: null };

	const ops = W.plan_ops(plan, ctx);
	const bad = op_issues(ops, ctx.cfg);

	if (length(bad)) {
		v.valid = false;
		v.errors = bad;
		return { validation: v, ops: null };
	}

	v.changes = U.changes_of(ops, W.LABEL);

	const rc = W.reconnect_of(plan, r.warnings, ctx);

	if (rc)
		v.reconnect = rc;

	return { validation: v, ops };
}

/* ── staging through orbo.apply ──────────────────────────────────────── */

/**
 * Replaces the caller's staged changes with `ops` as one change set labelled `label`, all or
 * nothing: `orbo.apply discard`, then `orbo.apply stage` in chunks of MAX_OPS; if a chunk is
 * refused, everything staged so far is discarded again. done(status) on success.
 */
function stage_set(ctx, ops, label, done) {
	apply(ctx, 'status', {}, (rc, st) => {
		if (rc != UBUS_STATUS_OK)
			return fail_apply(ctx, 'status', rc, st);

		if (st?.state in ['confirming', 'applying', 'rolling-back'])
			return fail(ctx, 'conflict', 'a change set is waiting for confirmation');

		const after_discard = (st2) => {
			if (!length(ops))
				return done(st2);

			let next;

			next = (i) => {
				const chunk = slice(ops, i, i + L.MAX_OPS);

				apply(ctx, 'stage', { ops: chunk, label }, (rc, out) => {
					if (rc == UBUS_STATUS_OK) {
						if (i + L.MAX_OPS < length(ops))
							return next(i + L.MAX_OPS);

						return done(out);
					}

					const refused = () => fail_apply(ctx, 'stage', rc, out, (f) => W.op_fields(chunk, f));

					if (i == 0)
						return refused();

					apply(ctx, 'discard', {}, refused);
				});
			};

			next(0);
		};

		if (st?.state != 'staged')
			return after_discard(st);

		apply(ctx, 'discard', {}, (rc, st2) => {
			if (rc != UBUS_STATUS_OK)
				return fail_apply(ctx, 'discard', rc, st2);

			after_discard(st2);
		});
	});
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_status(ctx) {
	respond(ctx, wizard_status());
}

function m_defaults(ctx) {
	respond(ctx, { plan: W.defaults_of(snapshot(), board_ports(), ssh_settings()) });
}

function m_timezones(ctx) {
	respond(ctx, { zones: map(ZONES, (z) => ({ name: z[0], tz: z[1] })) });
}

function m_validate(ctx, args) {
	if (type(args.plan) != 'object')
		return fail(ctx, 'invalid', 'plan must be an object', { plan: 'required' });

	respond(ctx, check_plan(args.plan, plan_ctx()).validation);
}

function m_stage(ctx, args) {
	if (!need_session(ctx))
		return;

	if (type(args.plan) != 'object')
		return fail(ctx, 'invalid', 'plan must be an object', { plan: 'required' });

	if (busy)
		return fail(ctx, 'conflict', `busy: ${busy}`);

	const plan = args.plan;
	const r = check_plan(plan, plan_ctx());

	if (!r.validation.valid)
		return fail(ctx, 'invalid', 'The plan has errors, nothing was staged', W.fields_of(r.validation.errors));

	claim(ctx, 'staging');

	stage_set(ctx, r.ops, W.LABEL, (st) => {
		const a = plan.admin ?? {};
		const admin = { ssh: { key_only: !!a.ssh?.key_only, keys: map(a.ssh?.keys ?? [], (k) => trim(k)) } };

		if (type(a.password) == 'string' && length(a.password))
			admin.password = a.password;

		if (!save_held({ sid: ctx.sid, at: time(), empty: !length(r.ops), admin }))
			return fail(ctx, 'unknown', `cannot write ${HELD_FILE}`);

		respond(ctx, st);
	});
}

/** Root password, as `passwd` does. True when /etc/shadow changed. */
function set_password(pw) {
	const before = readfile(`${ROOT}/etc/shadow`);
	const p = popen('passwd root >/dev/null 2>&1', 'w');

	if (!p)
		return false;

	p.write(`${pw}\n${pw}\n`);
	p.close();

	return readfile(`${ROOT}/etc/shadow`) != before;
}

function write_admin(admin) {
	if (admin.password && !set_password(admin.password))
		return 'cannot set the root password';

	const keys_ = admin.ssh?.keys ?? [];

	if (length(keys_)) {
		mkdir(`${ROOT}/etc/dropbear`, 0700);

		if (!write_private(AUTHORIZED_KEYS, join('\n', keys_) + '\n'))
			return `cannot write ${AUTHORIZED_KEYS}`;
	}

	const c = cursor();
	const want = admin.ssh?.key_only && length(keys_) ? 'off' : 'on';
	let changed = false;

	c.foreach('dropbear', 'dropbear', (s) => {
		for (let o in ['PasswordAuth', 'RootPasswordAuth'])
			if (s[o] != want) {
				c.set('dropbear', s['.name'], o, want);
				changed = true;
			}
	});

	if (changed) {
		c.commit('dropbear');
		system('/etc/init.d/dropbear restart >/dev/null 2>&1');
	}

	if (!c.get('orbo', 'main'))
		c.set('orbo', 'main', 'orbo');

	c.set('orbo', 'main', 'configured', '1');
	c.set('orbo', 'main', 'finished_at', `${time()}`);
	c.commit('orbo');

	return null;
}

function m_finish(ctx) {
	if (!need_session(ctx))
		return;

	if (busy)
		return fail(ctx, 'conflict', `busy: ${busy}`);

	const h = held();

	if (!h)
		return fail(ctx, 'not-found', 'Nothing was staged by the wizard');

	const finish = () => {
		const err = write_admin(h.admin ?? {});

		if (err)
			return fail(ctx, 'unknown', err);

		drop_held();
		respond(ctx, wizard_status());
	};

	if (h.empty)
		return finish();

	claim(ctx, 'finishing');

	apply(ctx, 'status', {}, (rc, st) => {
		if (rc != UBUS_STATUS_OK)
			return fail_apply(ctx, 'status', rc, st);

		const kept = st?.state == 'idle' && st?.last?.outcome == 'kept' && (st.last.at ?? 0) >= (h.at ?? 0);

		if (!kept)
			return fail(ctx, 'conflict', `The wizard change set was not kept (${st?.state}${st?.last ? ', last ' + st.last.outcome : ''})`);

		finish();
	});
}

function sh_quote(s) {
	return "'" + replace(s, "'", "'\\''") + "'";
}

function run(cmd) {
	const p = popen(cmd, 'r');

	if (!p)
		return null;

	const out = p.read('all');
	const rc = p.close();

	return rc == 0 ? out : null;
}

function m_restore(ctx, args) {
	if (!need_session(ctx))
		return;

	if (busy)
		return fail(ctx, 'conflict', `busy: ${busy}`);

	const a = args.archive;
	let raw;

	if (args.upload === true) {
		// system (#66): the archive uploaded in chunks with `orbo.system uploadStart/uploadChunk`
		// (uhttpd-mod-ubus caps a request body at 64 KiB, so an inline archive stops near 48 KiB).
		const up = json(readfile(`${UPLOAD_DIR}/upload.json`) ?? 'null');

		if (up?.kind != 'backup' || up?.state != 'complete')
			return fail(ctx, 'invalid', 'No backup uploaded', { archive: 'required' });

		raw = readfile(`${UPLOAD_DIR}/upload`);
	}
	else {
		if (type(a) != 'string' || !length(a))
			return fail(ctx, 'invalid', 'archive required', { archive: 'required' });

		if (length(a) > int((RESTORE_MAX + 2) / 3) * 4 + 4)
			return fail(ctx, 'invalid', 'Backup too large', { archive: 'too-long' });

		raw = b64dec(a);
	}

	if (raw == null || length(raw) < 2 || ord(raw, 0) != 0x1f || ord(raw, 1) != 0x8b)
		return fail(ctx, 'invalid', 'Not a backup archive', { archive: 'bad-value' });

	if (length(raw) > RESTORE_MAX)
		return fail(ctx, 'invalid', 'Backup too large', { archive: 'too-long' });

	mkdir(STATE_DIR, 0700);
	system(`rm -rf ${sh_quote(RESTORE_DIR)}`);
	mkdir(RESTORE_DIR, 0700);
	mkdir(`${RESTORE_DIR}/.delta`, 0700);

	const file = `${RESTORE_DIR}/backup.tar.gz`;
	const cleanup = () => system(`rm -rf ${sh_quote(RESTORE_DIR)}`);

	if (!write_private(file, raw)) {
		cleanup();
		return fail(ctx, 'unknown', 'cannot write the archive');
	}

	const listing = run(`tar -tzf ${sh_quote(file)} 2>/dev/null`);
	const entries = W.archive_entries(listing);

	if (listing == null || !length(entries.configs)) {
		cleanup();
		return fail(ctx, 'invalid', 'Not a backup archive', { archive: 'bad-value' });
	}

	const backup = {}, configs = [], skipped = [...entries.skipped];

	for (let name in entries.configs) {
		// Extracted to stdout and written by us: no path or link from the archive is followed.
		const text = run(`tar -xzOf ${sh_quote(file)} ${sh_quote(entries.paths[name])} 2>/dev/null`);

		if (text != null && writefile(`${RESTORE_DIR}/${name}`, text) != null) {
			const parsed = cursor(RESTORE_DIR, `${RESTORE_DIR}/.delta`).get_all(name);

			if (type(parsed) == 'object') {
				backup[name] = parsed;
				push(configs, name);
				continue;
			}
		}

		push(skipped, entries.paths[name]);
	}

	cleanup();

	if (!length(configs))
		return fail(ctx, 'invalid', 'The backup has no readable configuration', { archive: 'bad-value' });

	const ops = W.restore_ops(snapshot(), backup);
	const bad = op_issues(ops, snapshot());

	if (length(bad))
		return fail(ctx, 'invalid', 'The backup cannot be staged', { archive: 'bad-value' });

	claim(ctx, 'restoring');

	stage_set(ctx, ops, W.RESTORE_LABEL, (st) => {
		respond(ctx, { configs, skipped: sort(skipped), status: st });
	});
}

return {
	'orbo.wizard': {
		status: { args: {}, call: handler(m_status) },
		defaults: { args: {}, call: handler(m_defaults) },
		timezones: { args: {}, call: handler(m_timezones) },
		validate: { args: { plan: {} }, call: handler(m_validate) },
		stage: { args: { plan: {} }, call: handler(m_stage) },
		finish: { args: {}, call: handler(m_finish) },
		restore: { args: { archive: '', upload: false }, call: handler(m_restore) },
	},
};
