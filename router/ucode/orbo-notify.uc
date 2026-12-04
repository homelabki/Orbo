// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.notify`, notifications (#253, docs/api.md): ntfy, Telegram
// and e-mail for router events. The settings live in /etc/config/orbo_notify (mode 0600, not in
// the UI's UCI ACL); secrets (ntfy topic and token, Telegram token, e-mail password) are written
// here and never answered back: `get` says only whether one is saved (`<name>_set`).
// The settings are not network-affecting, so they are saved at once (no safe apply), like orbo.admin.
// Sending: router/lib/orbo/notifyq.uc; events come from /usr/libexec/orbo-event (hotplug),
// orbo.apply (rollbacks) and /usr/libexec/orbo-notify tick (busybox cron).

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as N from 'orbo.notify';
import * as NQ from 'orbo.notifyq';

const CONFIG = 'orbo_notify';
const FILE = `${getenv('ORBO_ROOT') ?? ''}/etc/config/${CONFIG}`;

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	const code = { invalid: UBUS_STATUS_INVALID_ARGUMENT, 'not-found': UBUS_STATUS_NOT_FOUND }[kind] ?? UBUS_STATUS_UNKNOWN_ERROR;

	req.reply({ error }, code);
	return null;
}

function guard(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.notify: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function queue() {
	return NQ.create(fs, { dir: getenv('ORBO_NOTIFY_DIR') ?? NQ.DIR });
}

function has_email() {
	return !!fs.access(NQ.MSMTP);
}

function view(cfg) {
	const st = queue().status();

	return N.view(cfg, { has_email: has_email(), queued: st.queued, last: st.last });
}

function m_get(req) {
	return view(NQ.settings(cursor()));
}

const TYPES = { main: 'notify', ntfy: 'channel', telegram: 'channel', email: 'channel' };

function m_set(req, args) {
	const c = cursor();
	const before = NQ.settings(c);
	const r = N.check_set(before, args, has_email());

	if (r.fields)
		return fail(req, 'invalid', 'invalid notification settings', r.fields);

	if (c.get(CONFIG, 'main') == null && !fs.stat(FILE)) {
		const f = fs.open(FILE, 'w', 0600);

		if (f) {
			f.write('');
			f.close();
		}
	}

	for (let s in r.sets) {
		if (c.get(CONFIG, s[0]) == null)
			c.set(CONFIG, s[0], TYPES[s[0]]);

		// An empty event list is stored as 'none': no list at all means every event (the default).
		const v = type(s[2]) == 'array' && !length(s[2]) ? ['none'] : s[2];

		c.set(CONFIG, s[0], s[1], v);
	}

	if (length(r.sets)) {
		c.commit(CONFIG);
		fs.chmod(FILE, 0600);
	}

	const after = NQ.settings(cursor());

	// The first time "new device" can fire: remember the devices already here, so only later ones count.
	const q = queue();

	if (N.wants(after, 'device-new', has_email()) && q.known_list() == null)
		q.remember(NQ.seed_macs(fs, c));

	if (!after.enabled)
		q.clear();

	return view(after);
}

function m_test(req, args) {
	const id = args.channel;

	if (!(id in N.CHANNELS))
		return fail(req, 'invalid', 'channel must be ntfy, telegram or email', { channel: 'bad-value' });

	const ctx = NQ.context(fs, cursor());

	if (!N.complete(ctx.cfg, id))
		return fail(req, 'invalid', 'the channel is not set up', { channel: 'required' });

	if (id == 'email' && !ctx.has_email)
		return fail(req, 'not-found', 'msmtp is not installed', { package: 'not-found' });

	const r = queue().test(ctx.cfg, id, ctx, time());

	// Only the reason code: the command's output may hold the token (Telegram's is in its URL).
	if (!r.ok)
		return fail(req, 'unknown', `the ${id} test was not delivered (${r.code})`, { channel: r.code });

	return { sent: true, channel: id };
}

return {
	'orbo.notify': {
		get: { args: {}, call: guard(m_get) },
		set: {
			args: { enabled: false, lang: '', events: {}, quiet: {}, rate_limit: 0, storage_pct: 0, channels: {} },
			call: guard(m_set),
		},
		test: { args: { channel: '' }, call: guard(m_test) },
	},
};
