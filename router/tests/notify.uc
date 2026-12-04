#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/notify.uc`, exit 0 = pass.
//
// Notifications (#253) against the real rpcd, hotplug writer, cron script, uclient-fetch and msmtp,
// with local stand-ins for the services (nothing leaves the VM):
//   1. package: sender, cron line, /etc/config/orbo_notify mode 0600 and outside the UI's UCI ACL
//   2. orbo.notify set/get: secrets saved, never answered back; known devices seeded
//   3. test through ntfy (a ucode HTTP server on 127.0.0.1): POST to the topic, title, token header;
//      a 401 comes back as `auth`
//   4. hotplug: a new unknown device is notified once; Internet down then back (with the outage)
//   5. quiet hours hold a notification, the cron tick sends it once they end
//   6. e-mail through msmtp to a ucode SMTP server (msmtp added from the feed; skipped without it)
//   7. off: nothing is queued or sent
// The settings and the known-device list are restored at the end.

import * as ubus from 'ubus';
import { popen, readfile, writefile, unlink, stat, mkdir, access } from 'fs';

const conn = ubus.connect();
const T = '/tmp/orbo-notify-test';
const HTTP_PORT = 18091, SMTP_PORT = 18025;
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) {
		failures++;
		printf('     state %s\n     queue %s\n', readfile('/tmp/orbo/notify/state.json') ?? '-', readfile('/tmp/orbo/notify/queue.json') ?? '-');
	}
	return cond;
}

function note(msg) {
	printf('note %s\n', msg);
}

function sh(cmd) {
	const p = popen(cmd + ' 2>&1', 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function wait_until(fn, seconds) {
	for (let i = 0; i < seconds * 4; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(250);
	}

	return null;
}

let err = null;

/** orbo.notify <method>; the ubus error (or null) in `err`. */
function call(method, args) {
	const r = conn.call('orbo.notify', method, args ?? {});

	err = r == null ? conn.error() : null;
	return r;
}

/* ── stand-in servers ────────────────────────────────────────────────── */

const SERVER = `
import * as socket from 'socket';
import { readfile, open } from 'fs';
const mode = ARGV[0], port = +ARGV[1], dir = ARGV[2];
const srv = socket.listen('127.0.0.1', port, null, 16, true);
function log(entry) { const f = open(dir + '/' + mode + '.log', 'a'); f.write(sprintf('%J\\n', entry)); f.close(); }
function readline(c, buf) {
	while (index(buf[0], '\\r\\n') < 0) { const d = c.recv(4096); if (d == null || d == '') return null; buf[0] += d; }
	const i = index(buf[0], '\\r\\n'), l = substr(buf[0], 0, i); buf[0] = substr(buf[0], i + 2); return l;
}
while (true) {
	const c = srv.accept();
	if (!c) continue;
	c.setopt(socket.SOL_SOCKET, socket.SO_RCVTIMEO, { tv_sec: 5, tv_usec: 0 });
	if (mode == 'http') {
		let req = '';
		while (index(req, '\\r\\n\\r\\n') < 0) { const d = c.recv(4096); if (d == null || d == '') break; req += d; }
		const hl = substr(req, 0, index(req, '\\r\\n\\r\\n'));
		const m = match(hl, /[Cc]ontent-[Ll]ength: *([0-9]+)/);
		let body = substr(req, index(req, '\\r\\n\\r\\n') + 4);
		while (m && length(body) < +m[1]) { const d = c.recv(4096); if (d == null || d == '') break; body += d; }
		// uclient-fetch sends the body chunked.
		if (match(hl, /Transfer-Encoding: chunked/i)) {
			while (index(body, '\r\n0\r\n') < 0 && substr(body, 0, 3) != '0\r\n') { const d = c.recv(4096); if (d == null || d == '') break; body += d; }
			let out = '', rest = body;
			while (true) {
				const i = index(rest, '\r\n');
				if (i < 0) break;
				const n = hex(substr(rest, 0, i));
				if (!n) break;
				out += substr(rest, i + 2, n);
				rest = substr(rest, i + 2 + n + 2);
			}
			body = out;
		}
		log({ head: hl, body });
		const st = trim(readfile(dir + '/status') ?? '200');
		c.send('HTTP/1.1 ' + st + ' X\\r\\nContent-Length: 2\\r\\nConnection: close\\r\\n\\r\\nok');
	}
	else {
		const buf = [''], lines = [];
		c.send('220 test ESMTP\\r\\n');
		let data = false, text = '';
		while (true) {
			const l = readline(c, buf);
			if (l == null) break;
			if (data) { if (l == '.') { data = false; c.send('250 OK queued\\r\\n'); } else text += l + '\\n'; continue; }
			push(lines, l);
			const v = uc(substr(l, 0, 4));
			if (v == 'EHLO' || v == 'HELO') c.send('250 test\\r\\n');
			else if (v == 'DATA') { data = true; c.send('354 go ahead\\r\\n'); }
			else if (v == 'QUIT') { c.send('221 bye\\r\\n'); break; }
			else c.send('250 OK\\r\\n');
		}
		log({ commands: lines, body: text });
	}
	c.close();
}
`;

function entries(mode) {
	return map(filter(split(readfile(`${T}/${mode}.log`) ?? '', '\n'), length), (l) => json(l));
}

function received(mode, text) {
	for (let e in entries(mode))
		if (index(sprintf('%J', e), text) >= 0)
			return e;

	return null;
}

/* ── setup ───────────────────────────────────────────────────────────── */

sh(`rm -rf ${T} && mkdir -p ${T}`);
writefile(`${T}/server.uc`, SERVER);

const saved_cfg = readfile('/etc/config/orbo_notify');
const saved_known = readfile('/etc/orbo/notify-known');

sh('rm -rf /tmp/orbo/notify');
sh(`(ucode ${T}/server.uc http ${HTTP_PORT} ${T} >${T}/http.err 2>&1 & echo $! >${T}/http.pid)`);
sleep(500);

/* 1. package */

check('sender installed', access('/usr/libexec/orbo-notify', 'x'));
check('cron line once a minute', match(readfile('/etc/crontabs/root') ?? '', /\* \* \* \* \* \/usr\/libexec\/orbo-notify tick/));
check('settings root-only (0600)', substr(sh('ls -l /etc/config/orbo_notify'), 0, 10) == '-rw-------', sh('ls -l /etc/config/orbo_notify'));
check('settings outside the UI\'s UCI ACL', index(readfile('/usr/share/rpcd/acl.d/orbo.json') ?? '', 'orbo_notify') < 0);

let g = call('get');

check('get answers', g?.channels?.ntfy != null, g);

/* 2. set / get */

let r = call('set', {
	enabled: true, lang: 'en', rate_limit: 30,
	quiet: { enabled: false },
	events: { 'device-new': true, internet: true, failover: true, storage: true, update: false, rollback: true },
	channels: { ntfy: { enabled: true, server: `http://127.0.0.1:${HTTP_PORT}`, topic: 'orbo-it-topic', token: 'tk_itsecret' } },
});

check('set saves', r?.enabled === true && r?.channels?.ntfy?.topic_set === true && r?.channels?.ntfy?.token_set === true, [r, err]);
check('no secret in the answer', index(sprintf('%J', r), 'orbo-it-topic') < 0 && index(sprintf('%J', r), 'tk_itsecret') < 0);
check('still 0600 after a save', substr(sh('ls -l /etc/config/orbo_notify'), 0, 10) == '-rw-------');
check('secrets in UCI', sh('uci -q get orbo_notify.ntfy.topic') == 'orbo-it-topic\n');
check('known devices seeded', saved_known != null || stat('/etc/orbo/notify-known') != null);

/* 3. test through ntfy */

r = call('test', { channel: 'ntfy' });
check('test sent', r?.sent === true, [r, err]);

const t1 = wait_until(() => received('http', 'Test%20notification'), 5);

check('POST to the topic with title and priority', t1 && match(t1.head, /^POST \/orbo-it-topic\?title=[^ ]*Test%20notification&priority=3&tags=white_check_mark HTTP/), t1?.head);
check('token as a bearer header', t1 && match(t1.head, /Authorization: Bearer tk_itsecret/), t1?.head);
check('message body', t1 && index(t1.body, 'Notifications from ') == 0, t1?.body);

writefile(`${T}/status`, '401');
r = call('test', { channel: 'ntfy' });
check('a 401 fails the test', r == null && err != null, [r, err]);
g = call('get');
check('reason recorded as auth', g?.last?.channels?.ntfy == 'auth', g?.last);
unlink(`${T}/status`);

/* 4. hotplug */

const before = length(entries('http'));

sh('env -i ACTION=add MACADDR=02:12:34:56:78:9a IPADDR=192.168.1.199 HOSTNAME=it-phone /usr/libexec/orbo-event dhcp');

const d1 = wait_until(() => received('http', 'it-phone'), 10);

check('new device notified', d1 && index(d1.body, 'it-phone connected (192.168.1.199, 02:12:34:56:78:9a)') == 0, d1);
check('known list has it', index(readfile('/etc/orbo/notify-known') ?? '', '02:12:34:56:78:9a') >= 0);

sh('env -i ACTION=add MACADDR=02:12:34:56:78:9a IPADDR=192.168.1.199 HOSTNAME=it-phone /usr/libexec/orbo-event dhcp');
sleep(3000);
check('the same device only once', length(entries('http')) == before + 1, length(entries('http')) - before);

sh('env -i ACTION=ifdown INTERFACE=wan DEVICE=eth1 /usr/libexec/orbo-event iface');
check('Internet down notified', wait_until(() => received('http', 'Internet%20is%20down'), 10));
sleep(1500);
sh('env -i ACTION=ifup INTERFACE=wan DEVICE=eth1 /usr/libexec/orbo-event iface');

const up = wait_until(() => received('http', 'Internet%20is%20back'), 10);

check('Internet back, with the outage', up && match(up.body, /^The Internet was down for [0-9]+ s, from /), up?.body);

/* 5. quiet hours */

const hm = trim(sh('date +%H:%M'));
const mins = int(substr(hm, 0, 2)) * 60 + int(substr(hm, 3, 2));
const hhmm = (m) => sprintf('%02d:%02d', int(((m + 1440) % 1440) / 60), (m + 1440) % 60);

call('set', { quiet: { enabled: true, start: hhmm(mins - 60), end: hhmm(mins + 60) } });

const n_quiet = length(entries('http'));

sh('env -i ACTION=add MACADDR=02:12:34:56:78:9b IPADDR=192.168.1.198 HOSTNAME=it-quiet /usr/libexec/orbo-event dhcp');
sleep(3000);
g = call('get');
check('held during quiet hours', length(entries('http')) == n_quiet && g?.queued == 1, [length(entries('http')) - n_quiet, g?.queued]);

call('set', { quiet: { enabled: false } });
sh('/usr/libexec/orbo-notify tick');
check('sent by the cron tick once they end', wait_until(() => received('http', 'it-quiet'), 5));
g = call('get');
check('queue empty', g?.queued == 0, g?.queued);

/* 6. e-mail */

let added_msmtp = false;

if (!access('/usr/bin/msmtp')) {
	sh('apk add msmtp >/dev/null 2>&1');
	added_msmtp = !!access('/usr/bin/msmtp');
}

if (!access('/usr/bin/msmtp'))
	note('msmtp is not in the feed: e-mail skipped');
else {
	sh(`(ucode ${T}/server.uc smtp ${SMTP_PORT} ${T} >${T}/smtp.err 2>&1 & echo $! >${T}/smtp.pid)`);
	sleep(500);

	r = call('set', { channels: { email: { enabled: true, host: '127.0.0.1', port: `${SMTP_PORT}`, security: 'none', user: '', from: 'router@example.org', to: 'me@example.org' } } });
	check('e-mail channel saved', r?.channels?.email?.enabled === true && r?.channels?.email?.installed === true, [r, err]);

	r = call('test', { channel: 'email' });
	check('e-mail test sent', r?.sent === true, [r, err, readfile(`${T}/smtp.err`)]);

	const m = wait_until(() => received('smtp', 'Test notification'), 5);

	check('SMTP dialogue: sender and recipient', m && 'MAIL FROM:<router@example.org>' in m.commands && 'RCPT TO:<me@example.org>' in m.commands, m?.commands);
	check('mail headers and body', m && index(m.body, 'Subject: ') >= 0 && index(m.body, 'Notifications from ') >= 0, m?.body);
	check('msmtp config removed', !stat('/tmp/orbo/notify/msmtprc'));

	call('set', { channels: { email: { enabled: false } } });
	sh(`kill $(cat ${T}/smtp.pid) 2>/dev/null`);
}

/* 7. off */

call('set', { enabled: false });

const n_off = length(entries('http'));

sh('env -i ACTION=add MACADDR=02:12:34:56:78:9c HOSTNAME=it-off /usr/libexec/orbo-event dhcp');
sh('/usr/libexec/orbo-notify tick');
sleep(2000);
g = call('get');
check('off: nothing sent or queued', length(entries('http')) == n_off && g?.queued == 0, [length(entries('http')) - n_off, g?.queued]);

/* cleanup */

sh(`kill $(cat ${T}/http.pid) 2>/dev/null`);

if (added_msmtp)
	sh('apk del msmtp >/dev/null 2>&1');

writefile('/etc/config/orbo_notify', saved_cfg ?? '');
sh('chmod 600 /etc/config/orbo_notify');

if (saved_known == null)
	unlink('/etc/orbo/notify-known');
else
	writefile('/etc/orbo/notify-known', saved_known);

sh(`rm -rf /tmp/orbo/notify ${T}`);

exit(failures ? 1 : 0);
