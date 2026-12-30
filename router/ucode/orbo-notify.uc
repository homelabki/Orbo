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
import * as R from 'orbo.rpc';
import * as W from 'orbo.weekly';	// weekly summary (#398)

const CONFIG = 'orbo_notify';
const FILE = `${getenv('ORBO_ROOT') ?? ''}/etc/config/${CONFIG}`;

const fail = R.fail;
const guard = R.guard('orbo.notify');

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

/**
 * weekly summary (#398): turned on, or its day or time changed: the first one goes out at the next chosen
 * time, never at once for one that has passed. Off: its record goes.
 */
function set_weekly(q, before, after, wanted) {
	if (!wanted) {
		if (!after.weekly.enabled || !after.enabled)
			q.weekly_drop();

		return;
	}

	const was = N.wants_weekly(before, has_email());

	if (was && before.weekly.day == after.weekly.day && before.weekly.time == after.weekly.time)
		return;

	const now = time();

	q.weekly((old) => ({ st: { ...((was ? W.check(old) : null) ?? W.fresh(now)), handled: now, saved: now }, flash: true }));
	q.update((s) => { delete s.weekly_next; });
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
	const weekly = N.wants_weekly(after, has_email());

	if ((weekly || N.wants(after, 'device-new', has_email())) && q.known_list() == null)
		q.remember(NQ.seed_macs(fs, c));

	if (!after.enabled)
		q.clear();

	set_weekly(q, before, after, weekly);

	return view(after);
}

/** weekly summary (#398): { title, body } as it would be sent now, or null. */
function weekly_message() {
	const p = fs.popen('/usr/libexec/orbo-weekly preview 2>/dev/null', 'r');
	const out = p ? p.read('all') : '';

	if (p)
		p.close();

	try {
		const m = json(out);

		return type(m?.title) == 'string' && type(m?.body) == 'string' ? m : null;
	}
	catch (e) {
		return null;
	}
}

function m_weekly_preview(req) {
	return weekly_message() ?? fail(req, 'unknown', 'the summary could not be made');
}

/** Sends a test message, or what `make()` returns, through channel `id` now. */
function send_now(req, id, make) {
	if (!(id in N.CHANNELS))
		return fail(req, 'invalid', 'channel must be ntfy, telegram or email', { channel: 'bad-value' });

	const ctx = NQ.context(fs, cursor());

	if (!N.complete(ctx.cfg, id))
		return fail(req, 'invalid', 'the channel is not set up', { channel: 'required' });

	if (id == 'email' && !ctx.has_email)
		return fail(req, 'not-found', 'msmtp is not installed', { package: 'not-found' });

	const m = make ? make() : null;

	if (make && !m)
		return fail(req, 'unknown', 'the summary could not be made');

	const r = queue().test(ctx.cfg, id, ctx, time(), m ? { ...m, priority: 3, tags: 'calendar' } : null);

	// Only the reason code: the command's output may hold the token (Telegram's is in its URL).
	if (!r.ok)
		return fail(req, 'unknown', `the ${id} test was not delivered (${r.code})`, { channel: r.code });

	return { sent: true, channel: id, ...(m ?? {}) };
}

function m_test(req, args) {
	return send_now(req, args.channel, null);
}

function m_weekly_send(req, args) {
	return send_now(req, args.channel, weekly_message);
}

return {
	'orbo.notify': {
		get: { args: {}, call: guard(m_get) },
		set: {
			args: { enabled: false, lang: '', events: {}, quiet: {}, rate_limit: 0, storage_pct: 0, weekly: {}, channels: {} },
			call: guard(m_set),
		},
		test: { args: { channel: '' }, call: guard(m_test) },
		weeklyPreview: { args: {}, call: guard(m_weekly_preview) },
		weeklySend: { args: { channel: '' }, call: guard(m_weekly_send) },
	},
};
