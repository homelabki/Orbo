// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wifipass` (#392, docs/api.md): several passwords on one Wi-Fi name.
//
//   status  the passwords by name and what each network can do; never a password
//   add     a new password, staged into the caller's safe apply
//   show    one password (write scope: not for read-only accounts)
//   revoke  removes one, staged; its devices are disconnected when it is applied
//
// Pure logic in router/lib/orbo/wifipass.uc. The passwords are in /etc/orbo-wifi-*.psk, readable by root and by
// hostapd's group only; they are never logged, labelled or left in UCI.

'use strict';

import { readfile, open, rename, mkdir, unlink, stat, lsdir, chmod, chown, popen } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as W from 'orbo.wifipass';
import * as U from 'orbo.uciops';
import { password } from 'orbo.guestpass';
import { is_client } from 'orbo.mesh';
import { FILE as SYNC_FILE } from 'orbo.wifisync';
import { files } from 'orbo.files';
import * as R from 'orbo.rpc';

const CONFIGS = ['wireless', 'network', 'orbo'];
/** Seconds a file nothing names is kept: a change waiting for Keep, an old backup put back. */
const KEEP = 7 * 86400;

const F = files({ readfile, open, rename, mkdir });
const handler = R.deferred('orbo.wifipass');
const C = R.caller(connect, 10, R.attempt('orbo.wifipass'));

function committed() {
	const c = cursor(), cfg = {};

	for (let n in CONFIGS)
		cfg[n] = c.get_all(n) ?? {};

	return cfg;
}

/** The caller's view (committed and staged); then(cfg). */
function staged(ctx, then) {
	const cfg = {};

	function next(i) {
		if (i >= length(CONFIGS))
			return then(cfg);

		C.acall(ctx, 'uci', 'get', { config: CONFIGS[i], ubus_rpc_session: ctx.sid }, (rc, data) => {
			if (rc == UBUS_STATUS_PERMISSION_DENIED)
				return R.fail(ctx, 'permission-denied', `uci get ${CONFIGS[i]} denied`);

			cfg[CONFIGS[i]] = data?.values ?? {};
			next(i + 1);
		});
	}

	next(0);
}

/** This router copies the Wi-Fi of another one (#354): passwords are made there. */
const follows = (cfg) => is_client(cfg) && F.load(SYNC_FILE)?.link != null;

/**
 * nl80211 asked in a process of its own. The module looks up the kernel's families once: when rpcd used it before
 * a Wi-Fi driver was loaded (a USB adapter's, installed later), it finds none until rpcd restarts.
 */
const FRESH = {
	const: {},
	request: (cmd, flags, args) => {
		const p = popen(`ucode -e 'const nl = require("nl80211"); printf("%J", map(filter(nl.request(nl.const.NL80211_CMD_GET_WIPHY, nl.const.NLM_F_DUMP, { wiphy: ${int(args.wiphy)}, split_wiphy_dump: true }) ?? [], (i) => i.supported_iftypes), (i) => ({ supported_iftypes: i.supported_iftypes })))' 2>/dev/null`, 'r');
		const out = p?.read('all');

		p?.close();

		return length(out) ? json(out) : null;
	},
};

function caps() {
	let st = null, nl = null;

	try {
		nl = require('nl80211');
		st = C.bus().call('network.wireless', 'status', {});
	}
	catch (e) {
		// No Wi-Fi: nothing is known.
	}

	const known = W.capable(st, readfile, nl);
	{ // TEMPORARY (#392)
		const f = open('/tmp/wifipass.dbg', 'a');
		const i = filter(map(values(st ?? {}), (r) => r?.interfaces?.[0]?.ifname), (x) => x)[0];
		let raw = null, ex = null, fresh = null;
		const idx = trim(readfile(`/sys/class/net/${i}/phy80211/index`) ?? 'null');
		try { raw = nl.request(nl.const.NL80211_CMD_GET_WIPHY, nl.const.NLM_F_DUMP, { wiphy: +idx, split_wiphy_dump: true }); } catch (e) { ex = `${e}`; }
		const nerr = nl?.error?.();
		try { fresh = FRESH.request(0, 0, { wiphy: idx }); } catch (e) { fresh = `${e}`; }
		const p = popen(`ucode -e 'const nl = require("nl80211"); const r = nl.request(nl.const.NL80211_CMD_GET_WIPHY, nl.const.NLM_F_DUMP, { wiphy: ${idx}, split_wiphy_dump: true }); printf("%s %J %J", type(r), length(r), nl.error())' 2>&1`, 'r');
		f.write(sprintf('st=%J if=%J idx=%J nl=%s raw=%s/%J ex=%J err=%J known=%J fresh=%J child=%J\n', keys(st ?? {}), i, idx, type(nl), type(raw), length(raw), ex, nerr, known, fresh, p.read('all')));
		p.close();
		f.close();
	}

	return length(filter(keys(st ?? {}), (r) => known[r] == null && length(filter(st[r]?.interfaces ?? [], (i) => i?.ifname))))
		? { ...W.capable(st, readfile, FRESH), ...known } : known;
}

/** A new file with `entries`, for hostapd (user and group `network`). Null when it cannot be written. */
function write(entries) {
	const raw = substr(readfile('/dev/urandom', 8) ?? '', 0, 8);

	if (length(raw) != 8)
		return null;

	const path = W.new_path(hexenc(raw)), tmp = `${path}.tmp`, text = W.format(entries);
	const f = open(tmp, 'w', 0600);

	if (!f)
		return null;

	const n = f.write(text);

	f.close();

	if (n != length(text) || !chown(tmp, 0, 'network') || !chmod(tmp, 0640) || !rename(tmp, path)) {
		unlink(tmp);
		return null;
	}

	return path;
}

/** Removes files no config names any more. */
function sweep(cfg) {
	const used = W.used_files([committed(), cfg]), now = time();

	for (let n in lsdir('/etc') ?? []) {
		const p = `/etc/${n}`, at = match(p, W.FILE_RE) && !used[p] ? stat(p)?.mtime : null;

		if (at != null && now - at > KEEP)
			unlink(p);
	}
}

function m_status(ctx) {
	const cfg = committed();

	R.respond(ctx, W.view(cfg, readfile, caps(), follows(cfg)));
}

function m_add(ctx, args) {
	if (!R.need_session(ctx))
		return;

	staged(ctx, (cfg) => {
		const g = W.group_at(cfg, args.section), path = g ? W.group_file(cfg, g) : null, can = caps();
		const entries = path ? W.parse(readfile(path)) : [];
		const now = committed(), g0 = W.group_at(now, args.section), p0 = g0 ? W.group_file(now, g0) : null;
		const bad = W.add_errors(cfg, args, entries, p0 ? W.parse(readfile(p0)) : [], can, follows(cfg));

		if (bad)
			return R.fail(ctx, 'invalid', 'nothing was staged', bad);

		const raw = readfile('/dev/urandom', 80) ?? '', key = length(args.key) ? args.key : password(substr(raw, 4));

		if (length(raw) < 4 || !key)
			return R.fail(ctx, 'unknown', 'no random bytes');

		const id = hexenc(substr(raw, 0, 4)), name = W.clean_name(args.name);
		const file = write([...entries, { id, ...(args.to != g.network ? { to: args.to } : {}), key }]);

		if (!file)
			return R.fail(ctx, 'unknown', 'cannot write the passwords');

		const b = U.builder(cfg);

		W.add_ops(b, g, { id, name, to: args.to, added: time() }, file, can);
		sweep(cfg);
		C.relay(ctx, 'stage', { ops: b.ops(), label: `Wi-Fi password: ${name}` });
	});
}

function m_revoke(ctx, args) {
	if (!R.need_session(ctx))
		return;

	staged(ctx, (cfg) => {
		const at = W.is_id(args.id) ? W.find(cfg, args.id, readfile) : null;
		const s = W.is_id(args.id) ? cfg.orbo[`wifi_pass_${args.id}`] : null;

		if (!at && !s)
			return R.fail(ctx, 'not-found', 'no such password', { id: 'not-found' });

		if (follows(cfg))
			return R.fail(ctx, 'invalid', 'nothing was staged', { role: 'not-allowed' });

		const rest = filter(at?.entries ?? [], (e) => e.id != args.id), file = length(rest) ? write(rest) : null;

		if (length(rest) && !file)
			return R.fail(ctx, 'unknown', 'cannot write the passwords');

		const b = U.builder(cfg);

		W.revoke_ops(b, at, args.id, file);
		sweep(cfg);
		C.relay(ctx, 'stage', { ops: b.ops(), label: `Wi-Fi password revoked: ${U.opt(s, 'name') ?? args.id}` });
	});
}

function m_show(ctx, args) {
	if (!R.need_session(ctx))
		return;

	staged(ctx, (cfg) => {
		const at = W.is_id(args.id) ? W.find(cfg, args.id, readfile) : null;

		if (!at)
			return R.fail(ctx, 'not-found', 'no such password', { id: 'not-found' });

		R.respond(ctx, { id: args.id, ssid: at.g.ssid, password: filter(at.entries, (e) => e.id == args.id)[0].key });
	});
}

return {
	'orbo.wifipass': {
		status: { args: {}, call: handler(m_status) },
		add: { args: { section: '', name: '', to: '', key: '' }, call: handler(m_add) },
		show: { args: { id: '' }, call: handler(m_show) },
		revoke: { args: { id: '' }, call: handler(m_revoke) },
	},
};
