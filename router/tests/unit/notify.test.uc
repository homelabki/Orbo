// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of notifications (#253): the pure logic (router/lib/orbo/notify.uc) and the queue,
// known devices and sending (router/lib/orbo/notifyq.uc) on an in-memory file system with a fake popen.

'use strict';

import { test, eq, ok, done } from 't';
import * as N from 'orbo.notify';
import * as NQ from 'orbo.notifyq';
import * as P from 'orbo.parental';

// 2026-11-20 12:00:00 UTC, a Friday.
const NOW = 1795176000;
const CET = P.parse_tz('CET-1CEST,M3.5.0,M10.5.0/3');

const RAW = {
	main: { '.type': 'notify', enabled: '1', events: ['device-new', 'internet', 'failover', 'storage', 'temperature', 'update', 'rollback'], rate_limit: '10' },
	ntfy: { '.type': 'channel', enabled: '1', server: 'https://ntfy.example.org/', topic: 'orbo-home-7f3a', token: 'tk_abcdef123' },
	telegram: { '.type': 'channel', enabled: '0', token: '123456:ABCDEFGHIJKLMNOPQRSTUVWXYZabc', chat_id: '-1001234' },
	email: { '.type': 'channel', enabled: '0', host: 'smtp.example.org', port: '465', security: 'tls', user: 'me@example.org', password: 'p"a\\ss', from: 'router@example.org', to: 'me@example.org, you@example.org' },
};

function memfs() {
	const F = { files: {}, dirs: {}, perms: {}, cmds: [], locks: [], busy: false, run: null };

	F.readfile = (p) => F.files[p];
	F.stat = (p) => F.dirs[p] ? { type: 'directory' } : (F.files[p] != null ? { type: 'file', size: length(F.files[p]) } : null);
	F.mkdir = (p, mode) => { F.dirs[p] = mode; return true; };
	F.access = (p) => F.files[p] != null;
	F.unlink = (p) => { const had = F.files[p] != null; delete F.files[p]; return had; };
	F.rename = (a, b) => {
		if (F.files[a] == null)
			return false;

		F.files[b] = F.files[a];
		F.perms[b] = F.perms[a];
		delete F.files[a];
		return true;
	};
	F.open = (p, mode, perm) => {
		if (substr(mode, 0, 1) == 'w')
			F.files[p] = '';
		else
			F.files[p] ??= '';

		F.perms[p] = perm;

		return {
			write: (s) => { F.files[p] += s; return length(s); },
			lock: (op) => {
				push(F.locks, `${p}:${op}`);

				// A sender elsewhere holds send.lock: a non-blocking try fails.
				return !(F.busy && op == 'xn');
			},
			close: () => true,
		};
	};
	F.popen = (cmd) => {
		push(F.cmds, cmd);

		// What the command would send, read now (the caller removes the files after).
		const sent = { cmd, body: F.files['/tmp/orbo/notify/body'], rc: F.files['/tmp/orbo/notify/msmtprc'] };
		const r = F.run ? F.run(sent) : { out: '', rc: 0 };

		push(F.sent ??= [], sent);
		return { read: () => r.out, close: () => r.rc };
	};

	return F;
}

function cfg(over) {
	const raw = json(sprintf('%J', RAW));

	for (let s, o in over ?? {})
		for (let k, v in o)
			raw[s][k] = v;

	return N.config(raw);
}

/* ── settings ─────────────────────────────────────────────────────────── */

test('config: defaults without a file, everything off', () => {
	const c = N.config(null);

	eq([c.enabled, c.lang, c.rate_limit, c.storage_pct, c.quiet], [false, 'en', 10, 90, { enabled: false, start: '22:00', end: '07:00' }]);
	eq(c.events, { 'device-new': true, internet: true, failover: true, storage: true, temperature: true, update: true, rollback: true, allowance: true, cable: true, speed: true });
	eq(c.channels.ntfy, { enabled: false, server: 'https://ntfy.sh', topic: '', token: '' });
	eq(N.ready_channels(c, true), []);
	eq(N.wants(c, 'internet', true), false);
});

test('config: values, trailing slash dropped, bad values fall back, none = no event', () => {
	const c = cfg();

	eq(c.channels.ntfy.server, 'https://ntfy.example.org');
	eq(c.channels.email.port, 465);
	eq(N.ready_channels(c, false), ['ntfy']);
	eq(N.wants(c, 'internet', false), true);

	const d = cfg({ main: { events: ['none'], rate_limit: '999', lang: 'de' }, ntfy: { topic: 'bad topic!' } });

	eq([d.events.internet, d.rate_limit, d.lang, d.channels.ntfy.topic], [false, 10, 'en', '']);
	eq(N.ready_channels(d, true), []);
});

test('view: no secret leaves, only *_set flags', () => {
	const v = N.view(cfg(), { has_email: true, queued: 2, last: { at: NOW, ok: true } });
	const text = sprintf('%J', v);

	for (let s in ['orbo-home-7f3a', 'tk_abcdef123', 'ABCDEFGHIJKLMNOPQRSTUVWXYZabc', 'p"a'])
		ok(index(text, s) < 0, `no ${s}`);

	eq(v.channels.ntfy, { enabled: true, server: 'https://ntfy.example.org', topic_set: true, token_set: true, ready: true });
	eq(v.channels.telegram, { enabled: false, chat_id: '-1001234', token_set: true, ready: true });
	eq([v.channels.email.password_set, v.channels.email.installed, v.channels.email.user], [true, true, 'me@example.org']);
	eq([v.queued, v.last.ok], [2, true]);
});

test('check_set: partial updates, secrets kept when absent and cleared with ""', () => {
	const r = N.check_set(cfg(), { channels: { ntfy: { server: 'http://192.168.1.20:8080/' } }, rate_limit: 5, lang: 'fr' }, false);

	eq(r.sets, [['main', 'lang', 'fr'], ['main', 'rate_limit', '5'], ['ntfy', 'server', 'http://192.168.1.20:8080']]);
	eq([r.cfg.channels.ntfy.topic, r.cfg.rate_limit], ['orbo-home-7f3a', 5]);

	const c = N.check_set(cfg(), { channels: { ntfy: { token: '' } } }, false);

	eq(c.sets, [['ntfy', 'token', '']]);
});

test('check_set: a channel turned on needs its values; e-mail needs msmtp', () => {
	eq(N.check_set(N.config(null), { channels: { telegram: { enabled: true } } }, false).fields,
		{ 'channels.telegram.token': 'required', 'channels.telegram.chat_id': 'required' });
	eq(N.check_set(N.config(null), { channels: { ntfy: { enabled: true, topic: 'x y' } } }, false).fields,
		{ 'channels.ntfy.topic': 'bad-value' });
	eq(N.check_set(N.config(null), { channels: { email: { enabled: true, host: 'smtp.example.org', from: 'a@example.org', to: 'b@example.org' } } }, false).fields,
		{ 'channels.email.enabled': 'not-found' });
	ok(N.check_set(N.config(null), { channels: { email: { enabled: true, host: 'smtp.example.org', from: 'a@example.org', to: 'b@example.org' } } }, true).sets);
	eq(N.check_set(cfg(), { channels: { telegram: { enabled: true } } }, false).sets, [['telegram', 'enabled', '1']]);
});

test('check_set: invalid arguments', () => {
	eq(N.check_set(cfg(), {
		enabled: 'yes', events: { internet: false, bogus: true }, quiet: { enabled: true, start: '25:00' },
		rate_limit: 0, storage_pct: 100, channels: { slack: {}, email: { port: 70000, to: 'a@b.co,c@d.co,e@f.co,g@h.co,i@j.co,k@l.co', user: 'x\ny' } },
	}, true).fields, {
		enabled: 'bad-value', 'events.bogus': 'not-allowed', 'quiet.start': 'bad-value', rate_limit: 'out-of-range',
		storage_pct: 'out-of-range', 'channels.slack': 'not-allowed', 'channels.email.port': 'out-of-range',
		'channels.email.to': 'too-many', 'channels.email.user': 'bad-value',
	});
	eq(N.check_set(cfg(), { quiet: { enabled: true, start: '07:00', end: '07:00' } }, true).fields, { 'quiet.end': 'bad-value' });
});

test('compose: a line slower than promised (#397), only the low directions', () => {
	const it = { event: 'speed', kind: 'low', ts: 0, p: { iface: 'Fiber', count: 3, down: 210, plan_down: 1000 } };

	eq(N.compose(it, { lang: 'en' }).body, 'Fiber: the last 3 scheduled speed tests were clearly below the speed of your plan. Latest: 210 of 1000 Mbps down. Nothing on the router explains it: ask your provider.');
	ok(index(N.compose({ ...it, p: { ...it.p, up: 9.5, plan_up: 20 } }, { lang: 'fr' }).body, '210 sur 1000 Mbit/s en réception, 9.5 sur 20 Mbit/s en envoi') > 0);
});

test('check_set: events become a list; all off is stored as such', () => {
	const r = N.check_set(cfg(), { events: { update: false, storage: false } }, false);

	eq(r.sets, [['main', 'events', ['device-new', 'internet', 'failover', 'temperature', 'rollback', 'allowance', 'cable', 'speed']], ['main', 'events_known', N.EVENTS]]);

	const off = { 'device-new': false, internet: false, failover: false, storage: false, temperature: false, update: false, rollback: false, allowance: false, cable: false, speed: false };

	eq(N.check_set(cfg(), { events: off }, false).sets, [['main', 'events', []], ['main', 'events_known', N.EVENTS]]);
});

/* ── time ─────────────────────────────────────────────────────────────── */

test('quiet hours: local time, across midnight', () => {
	const c = cfg({ main: { quiet: '1', quiet_start: '22:00', quiet_end: '07:00' } });

	// 12:00 UTC = 13:00 in Paris (CET in November).
	eq(N.in_quiet(c, CET, NOW), false);
	eq(N.in_quiet(c, CET, NOW + 9 * 3600), true, '22:00 local');
	eq(N.in_quiet(c, CET, NOW + 17 * 3600 + 59 * 60), true, '06:59 local');
	eq(N.in_quiet(c, CET, NOW + 18 * 3600), false, '07:00 local');
	eq(N.in_quiet(cfg({ main: { quiet: '1', quiet_start: '12:30', quiet_end: '14:00' } }), CET, NOW), true);
	eq(N.in_quiet(cfg(), CET, NOW + 9 * 3600), false, 'off');
	eq(N.clock(CET, NOW), '13:00');
});

test('rate limit and retry delay', () => {
	eq(N.rate_ok([NOW - 10, NOW - 20], 2, NOW), false);
	eq(N.rate_ok([NOW - 10, NOW - 3600], 2, NOW), true);
	eq(N.recent([NOW - 10, NOW - 4000, 'x'], NOW), [NOW - 10]);
	eq(map([1, 2, 3, 4, 5, 9], N.backoff), [60, 120, 240, 480, 900, 900]);
});

/* ── events → notifications ───────────────────────────────────────────── */

test('uplinks, single Internet: down once, back with the outage', () => {
	const s = {};

	eq(N.uplink_change(s, 'wan', 'ifup', false, NOW), [], 'first up: nothing');
	eq(N.uplink_change(s, 'wan6', 'ifdown', false, NOW), [], 'IPv6 twin ignored');
	eq(N.uplink_change(s, 'lan', 'ifdown', false, NOW), []);
	eq(N.uplink_change(s, 'wan', 'disconnected', false, NOW + 5), [{ event: 'internet', kind: 'down', ts: NOW + 5, p: { iface: 'wan' } }]);
	eq(N.uplink_change(s, 'wan', 'ifdown', false, NOW + 6), [], 'same state');
	eq(N.uplink_change(s, 'wan', 'connected', false, NOW + 905), [{ event: 'internet', kind: 'up', ts: NOW + 905, p: { iface: 'wan', since: NOW + 5 } }]);
	eq([s.online, s.down_since], [true, null]);
});

test('uplinks, dual WAN: failover and back, Internet down only when both are', () => {
	const s = {};

	N.uplink_change(s, 'wan', 'ifup', true, NOW);
	N.uplink_change(s, 'wan2', 'ifup', true, NOW);
	eq(N.uplink_change(s, 'wan', 'disconnected', true, NOW + 1), [{ event: 'failover', kind: 'down', ts: NOW + 1, p: { iface: 'wan', other: 'wan2' } }]);
	eq(N.uplink_change(s, 'wan2', 'ifdown', true, NOW + 2)[0].kind, 'down');
	eq(N.uplink_change(s, 'wan2', 'ifup', true, NOW + 62)[0].p, { iface: 'wan2', since: NOW + 2 });
	eq(N.uplink_change(s, 'wan', 'connected', true, NOW + 70), [{ event: 'failover', kind: 'up', ts: NOW + 70, p: { iface: 'wan' } }]);
	eq(N.uplink_change(s, 'wan2', 'ifdown', false, NOW + 80), [], 'single Internet: an uplink of two is no news');
});

test('device_new: dnsmasq add of an unknown MAC only', () => {
	const known = (m) => m == 'aa:bb:cc:00:00:01';

	eq(N.device_new({ ACTION: 'add', MACADDR: 'AA:BB:CC:00:00:02', IPADDR: '192.168.1.50', HOSTNAME: 'Pixel-8' }, known, NOW),
		{ event: 'device-new', kind: 'new', ts: NOW, p: { mac: 'aa:bb:cc:00:00:02', ip: '192.168.1.50', name: 'Pixel-8' } });
	eq(N.device_new({ ACTION: 'add', MACADDR: 'aa:bb:cc:00:00:01' }, known, NOW), null);
	eq(N.device_new({ ACTION: 'update', MACADDR: 'aa:bb:cc:00:00:03' }, known, NOW), null);
	eq(N.device_new({ ACTION: 'add', MACADDR: 'nope' }, known, NOW), null);
	eq(N.device_new({ ACTION: 'add', MACADDR: 'aa:bb:cc:00:00:04', HOSTNAME: 'x\ny' }, known, NOW).p, { mac: 'aa:bb:cc:00:00:04' });
});

test('rollbacks: only rolled-back apply events', () => {
	eq(N.rollbacks([
		{ ts: NOW, key: 'events.apply.kept.labels', params: { changes: 2 } },
		{ ts: NOW, key: 'events.apply.rolled-back.labels', params: { changes: 2, what: 'Wi-Fi, DNS', reason: 'timeout' } },
	]), [{ event: 'rollback', kind: 'rolled-back', ts: NOW, p: { changes: 2, what: 'Wi-Fi, DNS', reason: 'timeout' } }]);
});

/* ── texts ────────────────────────────────────────────────────────────── */

const CTX = { lang: 'en', host: 'Orbo Home', tz: CET, vendor: (m) => m == 'aa:bb:cc:00:00:09' ? 'Apple' : null };

test('compose: every event, English', () => {
	const m = (it) => N.compose({ ts: NOW, ...it }, CTX);

	eq(m({ event: 'device-new', p: { mac: 'aa:bb:cc:00:00:09', ip: '192.168.1.9' } }).body, 'A Apple device connected (192.168.1.9, aa:bb:cc:00:00:09).');
	eq(m({ event: 'device-new', p: { mac: 'aa:bb:cc:00:00:08', name: 'Pixel-8' } }).body, 'Pixel-8 connected (aa:bb:cc:00:00:08).');
	eq(m({ event: 'device-new', p: { mac: 'aa:bb:cc:00:00:08' } }).body, 'An unknown device connected (aa:bb:cc:00:00:08).');
	eq(m({ event: 'internet', kind: 'down', p: { iface: 'wan' } }), { title: 'Internet is down', body: 'wan lost the connection at 13:00.', priority: 4, tags: 'warning' });
	eq(m({ event: 'internet', kind: 'up', p: { iface: 'wan', since: NOW - 3720 } }).body, 'The Internet was down for 1 h 2 min, from 11:58 to 13:00.');
	eq(m({ event: 'internet', kind: 'up', p: { iface: 'wan' } }).body, 'The Internet works again since 13:00 (wan).');
	eq(m({ event: 'failover', kind: 'down', p: { iface: 'wan', other: 'wan2' } }).body, 'wan went down at 13:00. Traffic now uses wan2.');
	eq(m({ event: 'failover', kind: 'up', p: { iface: 'wan' } }).title, 'wan is back');
	eq(m({ event: 'storage', p: { pct: 93, free: 1572864 } }).body, 'The flash is 93% full (1.5 MB free). Remove packages you do not use in Orbo › Packages.');
	eq(m({ event: 'update', p: { version: '1.2.0' } }).title, 'Orbo update available');
	eq(m({ event: 'update', p: { version: '1.2.0', count: 3 } }).body, 'Orbo 1.2.0 and 3 other package updates are available.');
	eq(m({ event: 'update', p: { count: 4 } }).body, '4 package updates are available in Orbo › Packages.');
	eq(m({ event: 'rollback', p: { what: 'Wi-Fi' } }).body, 'Wi-Fi was not kept in time, so the router went back to the previous settings at 13:00.');
	eq(m({ event: 'rollback', p: {} }).body, 'The last change was not kept in time, so the router went back to the previous settings at 13:00.');
	eq(m({ event: 'bogus' }), null);
});

test('message: French, digest, size cap', () => {
	const fr = { ...CTX, lang: 'fr' };

	eq(N.message([{ event: 'internet', kind: 'down', ts: NOW, p: { iface: 'wan' } }], fr),
		{ title: 'Orbo Home: Internet est coupé', body: 'wan a perdu la connexion à 13:00.', priority: 4, tags: 'warning' });
	eq(N.message([{ event: 'test', ts: NOW, p: {} }], CTX).body, 'Notifications from Orbo Home work. You will get the events you chose in Orbo.');

	const d = N.message([
		{ event: 'device-new', ts: NOW - 60, p: { mac: 'aa:bb:cc:00:00:08', name: 'TV' } },
		{ event: 'storage', ts: NOW, p: { pct: 91, free: 2048 } },
	], CTX);

	eq([d.title, d.priority, d.tags], ['Orbo Home: 2 notifications', 4, 'bell']);
	eq(split(d.body, '\n')[0], '12:59 New device on the network: TV connected (aa:bb:cc:00:00:08).');

	const many = [];

	for (let i = 0; i < 200; i++)
		push(many, { event: 'device-new', ts: NOW, p: { mac: 'aa:bb:cc:00:00:08', name: `Device-${i}` } });

	ok(length(N.message(many, CTX).body) <= N.MAX_BODY + 3);
	eq(N.cut('ééé', 3), 'é…', 'never half a character');
	eq(N.message([], CTX), null);
});

/* ── requests ─────────────────────────────────────────────────────────── */

const FILES = { body: '/tmp/orbo/notify/body', rc: '/tmp/orbo/notify/msmtprc' };
const MSG = { title: "Orbo Home: L'Internet", body: 'Body ✓', priority: 4, tags: 'warning' };

test('request: ntfy POSTs the body with title, priority and tags in the URL, token as a header', () => {
	const r = N.request(cfg(), 'ntfy', MSG, FILES);

	eq(r.body, 'Body ✓');
	eq(r.cmd, "/bin/uclient-fetch -T 15 -O /dev/null --post-file='/tmp/orbo/notify/body' '--header=Authorization: Bearer tk_abcdef123' 'https://ntfy.example.org/orbo-home-7f3a?title=Orbo%20Home%3A%20L%27Internet&priority=4&tags=warning' 2>&1");
	ok(index(N.request(cfg({ ntfy: { token: '' } }), 'ntfy', MSG, FILES).cmd, 'Authorization') < 0, 'no token, no header');
});

test('request: Telegram sendMessage, form body', () => {
	const r = N.request(cfg(), 'telegram', MSG, FILES);

	eq(r.body, 'chat_id=-1001234&disable_web_page_preview=true&text=Orbo%20Home%3A%20L%27Internet%0A%0ABody%20%E2%9C%93');
	eq(r.cmd, "/bin/uclient-fetch -T 15 -O /dev/null --post-file='/tmp/orbo/notify/body' 'https://api.telegram.org/bot123456:ABCDEFGHIJKLMNOPQRSTUVWXYZabc/sendMessage' 2>&1");
});

test('request: e-mail through msmtp, quoted password, encoded subject', () => {
	const c = cfg();
	const r = N.request(c, 'email', { ...MSG, title: 'Orbo Home: Coupé' }, FILES);

	eq(r.cmd, "/usr/bin/msmtp -C '/tmp/orbo/notify/msmtprc' -t < '/tmp/orbo/notify/body' 2>&1");
	eq(split(r.body, '\r\n'), [
		'From: Orbo <router@example.org>', 'To: me@example.org, you@example.org', `Subject: =?UTF-8?B?${b64enc('Orbo Home: Coupé')}?=`,
		'MIME-Version: 1.0', 'Content-Type: text/plain; charset=UTF-8', 'Content-Transfer-Encoding: 8bit', 'Auto-Submitted: auto-generated',
		'', 'Body ✓', '',
	]);

	const rc = N.msmtprc(c.channels.email);

	ok(index(rc, 'password "p\\"a\\\\ss"\n') >= 0, rc);
	ok(index(rc, 'tls on\ntls_starttls off\n') >= 0);
	ok(index(N.msmtprc({ ...c.channels.email, user: '', security: 'starttls' }), 'auth off') >= 0);
});

test('classify: why a send failed', () => {
	eq(N.classify('ntfy', 8, 'HTTP error 401\n'), 'auth');
	eq(N.classify('telegram', 8, 'HTTP error 404\n'), 'not-found');
	eq(N.classify('ntfy', 8, 'HTTP error 429\n'), 'rate-limited');
	eq(N.classify('telegram', 8, 'HTTP error 400\n'), 'rejected');
	eq(N.classify('ntfy', 4, 'Connection error: Connection failed\n'), 'network');
	eq(N.classify('ntfy', 5, 'Connection error: Invalid SSL certificate\n'), 'tls');
	eq(N.classify('email', 77, 'msmtp: authentication failed (method PLAIN)\n'), 'auth');
	eq(N.classify('email', 69, 'msmtp: cannot connect to smtp.example.org, port 465\n'), 'network');
	eq(N.classify('email', 74, 'msmtp: TLS handshake failed\n'), 'tls');
	eq(N.classify('email', 127, 'sh: msmtp: not found'), 'missing');
});

/* ── queue and sending ───────────────────────────────────────────────── */

function ctx(c, now) {
	return { ...CTX, cfg: c, has_email: true, now: () => now };
}

test('enqueue: ids, "Internet back" replaces a queued "Internet down", capped', () => {
	const fs = memfs(), q = NQ.create(fs);

	eq(q.enqueue([{ event: 'internet', kind: 'down', ts: NOW, p: { iface: 'wan' } }]), 1);
	eq(q.enqueue([{ event: 'internet', kind: 'up', ts: NOW + 60, p: { iface: 'wan', since: NOW } }]), 1);
	eq(map(json(fs.files['/tmp/orbo/notify/queue.json']), (i) => [i.id, i.kind]), [[2, 'up']]);
	eq(fs.perms['/tmp/orbo/notify/queue.json'], 0600);
	eq(fs.dirs['/tmp/orbo/notify'], 0700);

	for (let i = 0; i < 60; i++)
		q.enqueue([{ event: 'storage', ts: NOW, p: {} }]);

	eq(q.status().queued, N.MAX_QUEUE);
	eq(q.enqueue([]), 0);
});

test('flush: one message to every ready channel, the queue empties, files removed', () => {
	const fs = memfs(), q = NQ.create(fs);
	const c = cfg({ telegram: { enabled: '1' } });

	q.enqueue([{ event: 'internet', kind: 'down', ts: NOW, p: { iface: 'wan' } }, { event: 'storage', ts: NOW, p: { pct: 95, free: 1024 } }]);
	eq(q.flush(ctx(c, NOW)), 'sent');
	eq(length(fs.sent), 2);
	ok(index(fs.sent[0].cmd, 'ntfy.example.org') > 0 && index(fs.sent[1].cmd, 'api.telegram.org') > 0);
	ok(index(fs.sent[0].body, 'Internet is down: wan lost') > 0, fs.sent[0].body);
	eq(q.status(), { queued: 0, last: { at: NOW, ok: true, channels: { ntfy: 'ok', telegram: 'ok' } } });
	eq([fs.files['/tmp/orbo/notify/body'], fs.perms['/tmp/orbo/notify/body']], [null, 0600]);
	eq(q.flush(ctx(c, NOW)), 'empty');
});

test('flush: e-mail writes msmtp\'s config 0600 and removes it', () => {
	const fs = memfs(), q = NQ.create(fs);

	q.enqueue([{ event: 'update', ts: NOW, p: { version: '1.2.0' } }]);
	eq(q.flush(ctx(cfg({ ntfy: { enabled: '0' }, email: { enabled: '1' } }), NOW)), 'sent');
	ok(index(fs.sent[0].rc, 'host smtp.example.org\nport 465\n') >= 0);
	eq([fs.files['/tmp/orbo/notify/msmtprc'], fs.perms['/tmp/orbo/notify/msmtprc']], [null, 0600]);
	eq(q.flush({ ...ctx(cfg({ ntfy: { enabled: '0' }, email: { enabled: '1' } }), NOW), has_email: false }), 'empty');
});

test('flush: quiet hours, rate limit, off, events no longer chosen', () => {
	const fs = memfs(), q = NQ.create(fs);
	const it = { event: 'device-new', ts: NOW, p: { mac: 'aa:bb:cc:00:00:08' } };

	q.enqueue([it]);
	eq(q.flush(ctx(cfg({ main: { quiet: '1', quiet_start: '12:00', quiet_end: '14:00' } }), NOW)), 'quiet');
	eq(q.flush(ctx(cfg({ main: { enabled: '0' } }), NOW)), 'off');
	eq(q.status().queued, 1);

	q.update((s) => { s.sent = [NOW - 100, NOW - 50]; });
	eq(q.flush(ctx(cfg({ main: { rate_limit: '2' } }), NOW)), 'limited');
	eq(q.flush(ctx(cfg({ main: { rate_limit: '3' } }), NOW)), 'sent');
	eq(q.state().sent, [NOW - 100, NOW - 50, NOW]);

	q.enqueue([it]);
	eq(q.flush(ctx(cfg({ main: { events: ['internet'] } }), NOW)), 'empty');
	eq(length(fs.sent), 1);
});

test('flush: a failed send stays queued and waits longer each time; old items expire', () => {
	const fs = memfs(), q = NQ.create(fs);

	fs.run = () => ({ out: 'HTTP error 401\n', rc: 8 });
	q.enqueue([{ event: 'storage', ts: NOW, p: { pct: 95, free: 1024 } }]);
	eq(q.flush(ctx(cfg(), NOW)), 'failed');
	eq([q.state().fails, q.state().retry_at, q.status().last.channels], [1, NOW + 60, { ntfy: 'auth' }]);
	eq(q.flush(ctx(cfg(), NOW + 30)), 'wait');
	eq(q.flush(ctx(cfg(), NOW + 60)), 'failed');
	eq(q.state().retry_at, NOW + 180);

	fs.run = null;
	eq(q.flush(ctx(cfg(), NOW + 180)), 'sent');
	eq([q.state().fails, q.state().retry_at], [null, null]);

	q.enqueue([{ event: 'storage', ts: NOW, p: {} }]);
	eq(q.flush(ctx(cfg(), NOW + N.MAX_AGE + 1)), 'empty');
});

test('flush: another sender holds the lock', () => {
	const fs = memfs(), q = NQ.create(fs);

	q.enqueue([{ event: 'storage', ts: NOW, p: {} }]);
	fs.busy = true;
	eq(q.flush(ctx(cfg(), NOW)), 'busy');
	eq(q.status().queued, 1);
});

test('test: sends now (quiet hours do not apply) and records the result', () => {
	const fs = memfs(), q = NQ.create(fs);
	const c = cfg({ main: { quiet: '1', quiet_start: '12:00', quiet_end: '14:00' } });

	eq(q.test(c, 'ntfy', ctx(c, NOW), NOW), { ok: true });
	ok(index(fs.sent[0].cmd, 'title=Orbo%20Home%3A%20Test%20notification') > 0, fs.sent[0].cmd);

	fs.run = () => ({ out: 'Connection error: Connection failed\n', rc: 4 });
	eq(q.test(c, 'telegram', ctx(c, NOW), NOW), { ok: false, code: 'network' });
	eq(q.status().last, { at: NOW, test: true, channels: { telegram: 'network' } });
});

test('known devices: seeded first, then each new MAC once', () => {
	const fs = memfs(), q = NQ.create(fs, { known: '/etc/orbo/notify-known' });
	const env = { ACTION: 'add', MACADDR: 'aa:bb:cc:00:00:02' };

	eq(q.new_device(env, NOW, () => ['aa:bb:cc:00:00:01', 'aa:bb:cc:00:00:02']), null, 'in the seed');
	eq(q.new_device({ ...env, MACADDR: 'aa:bb:cc:00:00:03' }, NOW, () => [])?.p, { mac: 'aa:bb:cc:00:00:03' });
	eq(q.new_device({ ...env, MACADDR: 'aa:bb:cc:00:00:03' }, NOW, () => []), null, 'once');
	eq(fs.files['/etc/orbo/notify-known'], 'aa:bb:cc:00:00:01\naa:bb:cc:00:00:02\naa:bb:cc:00:00:03\n');
	eq(q.remember(['aa:bb:cc:00:00:01', 'bad']), 0);
});

test('seeds: leases, ARP', () => {
	eq(NQ.lease_macs('1795176000 AA:BB:CC:00:00:01 192.168.1.5 tv 01:aa\n0 bogus\n'), ['aa:bb:cc:00:00:01']);
	eq(NQ.arp_macs('IP address HW type Flags HW address Mask Device\n192.168.1.7 0x1 0x2 aa:bb:cc:00:00:07 * br-lan\n192.168.1.8 0x1 0x0 00:00:00:00:00:00 * br-lan\n'),
		['aa:bb:cc:00:00:07']);
});

test('storage notice: once over the threshold, again only after dropping 5 points under', () => {
	const s = {}, fl = (pct) => ({ total: 1000, used: pct * 10, free: 1000 - pct * 10 });

	eq(NQ.storage_item(s, fl(89), 90, NOW), null);
	eq(NQ.storage_item(s, fl(92), 90, NOW), { event: 'storage', kind: 'low', ts: NOW, p: { pct: 92, free: 80 } });
	eq(NQ.storage_item(s, fl(95), 90, NOW), null);
	eq(NQ.storage_item(s, fl(87), 90, NOW), null);
	eq(s.storage_low, true, 'still within 5 points');
	NQ.storage_item(s, fl(84), 90, NOW);
	ok(NQ.storage_item(s, fl(91), 90, NOW));
	eq(NQ.storage_item(s, null, 90, NOW), null);
});

test('update notice: Orbo version and the number of other updates', () => {
	eq(NQ.update_item({ orbo: '1.2.0-r1', 'luci-base': '1', busybox: '2' }, NOW), { event: 'update', kind: 'orbo', ts: NOW, p: { version: '1.2.0-r1', count: 2 }, sig: '1.2.0-r1|2' });
	eq(NQ.update_item({ busybox: '2' }, NOW).p, { count: 1 });
	eq(NQ.update_item({}, NOW), null);
});

test('spawn_flush: detached', () => {
	let cmd = null;

	NQ.spawn_flush((c) => { cmd = c; return 0; });
	eq(cmd, '/usr/libexec/orbo-notify flush </dev/null >/dev/null 2>&1 &');
});

test('device approval (#358): a waiting device says where to approve it', () => {
	const item = { event: 'device-new', kind: 'new', ts: 1795176000, p: { mac: 'aa:bb:cc:00:00:03', name: 'phone', waiting: true } };
	const en = N.compose(item, { lang: 'en', ui: 'http://10.0.0.1:8888/' }), fr = N.compose(item, { lang: 'fr' });

	eq(en.title, 'New device waiting for approval');
	ok(index(en.body, 'http://10.0.0.1:8888/#/clients/AA:BB:CC:00:00:03') > 0);
	ok(index(fr.body, 'http://192.168.1.1:8888/#/clients/AA:BB:CC:00:00:03') > 0);
	eq(N.compose({ ...item, p: { mac: 'aa:bb:cc:00:00:03' } }, { lang: 'en' }).title, 'New device on the network');

	const cur = (o) => ({ get: (c, s, k) => o[k] });

	eq(NQ.ui_url(cur({ ipaddr: ['192.168.7.1/24'], listen_http: ['0.0.0.0:9000', '[::]:9000'] })), 'http://192.168.7.1:9000/');
	eq(NQ.ui_url(cur({})), 'http://192.168.1.1:8888/');
});

/* ── weekly summary (#398) ────────────────────────────────────────────── */

test('weekly: off by default, validated', () => {
	eq(N.config(null).weekly, { enabled: false, day: 'mon', time: '09:00' });
	eq(N.check_set(cfg(), { weekly: { enabled: true, day: 'sun', time: '18:30' } }, false).sets,
		[['main', 'weekly', '1'], ['main', 'weekly_day', 'sun'], ['main', 'weekly_time', '18:30']]);
	eq(N.check_set(cfg(), { weekly: { enabled: 1, day: 'someday', time: '25:00', x: 1 } }, false).fields,
		{ 'weekly.enabled': 'bad-value', 'weekly.day': 'bad-value', 'weekly.time': 'bad-value', 'weekly.x': 'not-allowed' });
	eq([N.wants_weekly(cfg(), false), N.wants_weekly(cfg({ main: { weekly: '1' } }), false), N.wants_weekly(cfg({ main: { weekly: '1' }, ntfy: { enabled: '0' } }), false)], [false, true, false]);
});

test('weekly: sent alone after the others, kept three days, marked as sent on flash', () => {
	const fs = memfs(), q = NQ.create(fs, {});
	const c = cfg({ main: { weekly: '1' } });
	const ctx = { cfg: c, has_email: false, lang: 'en', host: 'Orbo', tz: CET, now: () => NOW };
	const it = { event: 'weekly', kind: 'weekly', ts: NOW - 2 * 86400, p: { body: 'Week {host}\n<b>_x_', slot: NOW - 2 * 86400 } };

	q.weekly(() => ({ st: { v: 1, since: 1, handled: 1 }, flash: true }));
	eq([q.enqueue_weekly(it), q.enqueue_weekly(it)], [true, false]);
	q.enqueue([{ event: 'storage', kind: 'low', ts: NOW, p: { pct: 91, free: 1 } }, { event: 'storage', kind: 'low', ts: NOW - 2 * 86400, p: { pct: 91, free: 1 } }]);
	eq(q.flush(ctx), 'sent');
	eq(length(fs.sent), 2);
	ok(index(fs.sent[0].body, 'The flash is 91% full') == 0);
	eq(fs.sent[1].body, 'Week {host}\n<b>_x_', 'as is');
	eq(json(fs.files['/etc/orbo/notify-weekly.json']).handled, it.ts);
	eq(fs.perms['/etc/orbo/notify-weekly.json'], 0600);
	q.weekly_drop();
	eq([q.weekly_read(), fs.files['/etc/orbo/notify-weekly.json']], [null, null]);
});

test('weekly: a failed send keeps it, not marked', () => {
	const fs = memfs(), q = NQ.create(fs, {});

	fs.run = () => ({ out: 'Connection failed', rc: 4 });
	q.weekly(() => ({ st: { v: 1, since: 1, handled: 1 }, flash: true }));
	q.enqueue_weekly({ event: 'weekly', kind: 'weekly', ts: NOW, p: { body: 'x', slot: NOW } });
	eq(q.flush({ cfg: cfg({ main: { weekly: '1' } }), has_email: false, host: 'Orbo', tz: CET, now: () => NOW }), 'failed');
	eq([q.status().queued, q.weekly_read().handled], [1, 1]);
});

done();
