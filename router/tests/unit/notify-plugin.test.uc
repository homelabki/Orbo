// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.notify (#253) with the fake fs and uci: get never returns a secret, set validates and saves
// (0600), the known-device list is seeded, test sends through the fake uclient-fetch and reports
// only a reason code.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in { UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_UNKNOWN_ERROR: 9 })
	global[k] = v;

const TOKEN = '123456:ABCDEFGHIJKLMNOPQRSTUVWXYZabc';

global.FAKE = {
	wall: 1795176000,
	files: {
		'/etc/config/orbo_notify': '',
		'/proc/sys/kernel/hostname': 'OrboHome\n',
		'/tmp/dhcp.leases': '1795180000 aa:bb:cc:00:00:01 192.168.1.10 tv *\n',
	},
	uciconf: {
		orbo_notify: {
			main: { '.type': 'notify', '.name': 'main', enabled: '0' },
			ntfy: { '.type': 'channel', '.name': 'ntfy', enabled: '0', server: 'https://ntfy.sh' },
			telegram: { '.type': 'channel', '.name': 'telegram', enabled: '0', token: TOKEN, chat_id: '42' },
			email: { '.type': 'channel', '.name': 'email', enabled: '0' },
		},
		system: { s: { '.type': 'system', timezone: 'UTC0' } },
		dhcp: { h1: { '.type': 'host', mac: 'AA:BB:CC:00:00:02' } },
	},
	sent: [],
};
global.FAKE.popen = (cmd) => {
	push(global.FAKE.sent, { cmd, body: global.FAKE.files['/tmp/orbo/notify/body'] });
	return global.FAKE.reply ?? { out: '', rc: 0 };
};

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-notify.uc')()['orbo.notify'];

function call(method, args) {
	const replies = [];
	const req = { args: { ...(args ?? {}) }, reply: (data, code) => push(replies, { code: code ?? 0, data }) };
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	return replies[0];
}

test('get: settings without secrets', () => {
	const r = call('get').data;

	eq([r.enabled, r.channels.telegram, r.channels.email.installed], [false, { enabled: false, chat_id: '42', token_set: true, ready: true }, false]);
	ok(index(sprintf('%J', r), 'ABCDEFGHIJ') < 0);
});

test('set: invalid values are refused with field codes, nothing saved', () => {
	const r = call('set', { channels: { ntfy: { enabled: true } }, rate_limit: 500 });

	eq([r.code, r.data.error.kind, r.data.error.fields], [2, 'invalid', { rate_limit: 'out-of-range', 'channels.ntfy.topic': 'required' }]);
	eq(global.FAKE.commits, null);
});

test('set: saves, keeps the file root-only, seeds the known devices, answers without secrets', () => {
	const r = call('set', { enabled: true, lang: 'fr', channels: { ntfy: { enabled: true, topic: 'orbo-secret-topic', token: 'tk_secret' } }, events: { update: false } });

	eq(r.code, 0);
	eq(global.FAKE.uciconf.orbo_notify.ntfy.topic, 'orbo-secret-topic');
	eq(global.FAKE.uciconf.orbo_notify.main.events, ['device-new', 'internet', 'failover', 'storage', 'temperature', 'rollback', 'allowance', 'cable', 'speed']);
	eq(global.FAKE.commits, ['orbo_notify']);
	eq(global.FAKE.modes['/etc/config/orbo_notify'], 0600);
	eq([r.data.enabled, r.data.lang, r.data.channels.ntfy.topic_set, r.data.channels.ntfy.token_set, r.data.events.update], [true, 'fr', true, true, false]);
	ok(index(sprintf('%J', r.data), 'secret') < 0, 'no secret in the answer');
	eq(global.FAKE.files['/etc/orbo/notify-known'], 'aa:bb:cc:00:00:01\naa:bb:cc:00:00:02\n');
});

test('set: every event off is stored as none, not as the default', () => {
	call('set', { events: { 'device-new': false, internet: false, failover: false, storage: false, temperature: false, update: false, rollback: false, allowance: false, cable: false, speed: false } });
	eq(global.FAKE.uciconf.orbo_notify.main.events, ['none']);
	eq(call('get').data.events.internet, false);
	call('set', { events: { internet: true, 'device-new': true, rollback: true, storage: true, failover: true } });
});

test('set: e-mail cannot be turned on without msmtp', () => {
	const r = call('set', { channels: { email: { enabled: true, host: 'smtp.example.org', from: 'a@example.org', to: 'b@example.org' } } });

	eq(r.data.error.fields, { 'channels.email.enabled': 'not-found' });
});

test('test: sends the message, French title with the router name', () => {
	const r = call('test', { channel: 'ntfy' });

	eq(r.data, { sent: true, channel: 'ntfy' });
	ok(index(global.FAKE.sent[0].cmd, "'https://ntfy.sh/orbo-secret-topic?title=OrboHome%3A%20Notification%20de%20test&priority=3&tags=white_check_mark'") > 0, global.FAKE.sent[0].cmd);
	ok(index(global.FAKE.sent[0].body, 'Les notifications de OrboHome fonctionnent') == 0);
	eq(global.FAKE.files['/tmp/orbo/notify/body'], null, 'body removed');
});

test('test: a refusal comes back as a reason code, never the output or the token', () => {
	global.FAKE.reply = { out: `Downloading 'https://api.telegram.org/bot${TOKEN}/sendMessage'\nHTTP error 401\n`, rc: 8 };

	const r = call('test', { channel: 'telegram' });

	eq([r.code, r.data.error.kind, r.data.error.fields], [9, 'unknown', { channel: 'auth' }]);
	ok(index(sprintf('%J', r.data), 'ABCDEFGHIJ') < 0);
	eq(call('get').data.last.channels, { telegram: 'auth' });
	global.FAKE.reply = null;
});

test('test: unknown or unconfigured channel, e-mail without msmtp', () => {
	eq(call('test', { channel: 'sms' }).data.error.fields, { channel: 'bad-value' });
	eq(call('test', { channel: 'email' }).data.error.fields, { channel: 'required' });
});

test('weekly summary (#398): turning it on starts its record, preview and send are the same message', () => {
	const rec = '/etc/orbo/notify-weekly.json';

	eq(call('get').data.weekly, { enabled: false, day: 'mon', time: '09:00' });
	call('set', { weekly: { enabled: true, day: 'sun' } });

	const st = json(global.FAKE.files[rec]);

	ok(st.handled >= global.FAKE.wall && st.since == st.handled, 'nothing due for a time already passed');
	call('set', { rate_limit: 9 });
	eq(json(global.FAKE.files[rec]).since, st.since);

	const popen = global.FAKE.popen;

	global.FAKE.popen = (cmd) => index(cmd, 'orbo-weekly') > 0 ? { out: '{ "title": "OrboHome: S", "body": "a\\nb" }\n', rc: 0 } : popen(cmd);
	global.FAKE.sent = [];
	eq(call('weeklyPreview').data, { title: 'OrboHome: S', body: 'a\nb' });
	eq(length(global.FAKE.sent), 0);
	eq(call('weeklySend', { channel: 'ntfy' }).data, { sent: true, channel: 'ntfy', title: 'OrboHome: S', body: 'a\nb' });
	eq(global.FAKE.sent[0].body, 'a\nb');
	eq(call('weeklySend', { channel: 'sms' }).data.error.fields, { channel: 'bad-value' });
	global.FAKE.popen = popen;
	eq(call('weeklyPreview').data.error.kind, 'unknown');

	call('set', { weekly: { enabled: false } });
	eq(global.FAKE.files[rec], null, 'record removed');
});

test('set: turning notifications off clears the queue', () => {
	global.FAKE.files['/tmp/orbo/notify/queue.json'] = '[{"id":1,"event":"storage","ts":1795176000,"p":{}}]';
	eq(call('get').data.queued, 1);
	eq(call('set', { enabled: false }).data.queued, 0);
});

done();
