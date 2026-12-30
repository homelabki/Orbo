#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/terminal.uc`, exit 0 = pass.
// Takes about half a minute (ttyd and its libraries from the official feed).
//
// Terminal (#202) against the real rpcd, ttyd and kernel:
//   1. `apk add --no-scripts ttyd` (what the install card does); skipped with a note when the feed
//      has no ttyd; the stock ttyd service is not running (nothing on 7681)
//   2. orbo.terminal open with the page's own arguments (tls and host, #310: rpcd refused host while
//      the method did not declare it): ttyd listens on the LAN address only (never 0.0.0.0), port 8890
//   3. auth is required: / and a wrong secret are 404; WebSocket upgrades without the secret path,
//      without an Origin or from another origin are refused; the secret path serves ttyd's page
//   4. one client: the first WebSocket gets 101 and a shell, a second one is refused; when the
//      first leaves, ttyd exits by itself (--once) and the watchdog removes the session
//   5. open over TLS (Orbo's certificate), open again stops the first, close stops ttyd
//   6. #284: a ttyd that ends at once (a stand-in /usr/bin/orbo-ttyd, preferred over ttyd): open
//      fails without waiting, with its stderr and its syslog lines (#271), and leaves nothing behind.
//      The real orbo-ttyd is aarch64 and this VM x86/64: package/orbo-ttyd/tests runs it (qemu-user).
// It removes ttyd again at the end when it installed it.

import * as ubus from 'ubus';
import { popen, access, readfile, writefile, stat, lsdir, open } from 'fs';
import { big_endian } from 'orbo.files';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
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

// /proc/net/tcp is in host byte order (#403).
const BIG = big_endian({ open });

/** IPv4 addresses listening on a TCP port (/proc/net/tcp, state 0A). */
function listeners(port) {
	const out = [];

	for (let l in split(readfile('/proc/net/tcp') ?? '', '\n')) {
		const m = match(l, /^ *[0-9]+: ([0-9A-F]{8}):([0-9A-F]{4}) [0-9A-F]{8}:[0-9A-F]{4} 0A /);

		if (m && hex(m[2]) == port)
			push(out, join('.', map(BIG ? [0, 2, 4, 6] : [6, 4, 2, 0], (i) => hex(substr(m[1], i, 2)))));
	}

	return out;
}

/** HTTP status of a GET with uclient-fetch (0 when it could not connect). */
function http_status(url) {
	const out = sh(`{ uclient-fetch --no-check-certificate -O /dev/null '${url}' 2>&1; echo "rc=$?"; }`);
	const code = match(out, /HTTP error ([0-9]+)/);

	if (code)
		return int(code[1]);

	return match(out, /rc=0/) ? 200 : 0;
}

let socket = null;

try {
	socket = require('socket');
}
catch (e) {
	socket = null;
}

/** A raw WebSocket upgrade; returns [socket, status line] (keep the socket to stay connected). */
function ws(host, port, path, origin) {
	const s = socket.connect(host, `${port}`);

	if (!s)
		return [null, ''];

	let req = `GET ${path} HTTP/1.1\r\nHost: ${host}:${port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n` +
		'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: tty\r\n';

	if (origin)
		req += `Origin: ${origin}\r\n`;

	s.send(req + '\r\n');
	s.setopt(socket.SOL_SOCKET, socket.SO_RCVTIMEO, { tv_sec: 3, tv_usec: 0 });

	const resp = s.recv(1024) ?? '';

	return [s, split(resp, '\r\n')[0] ?? ''];
}

/** Running orbo-terminal watchdogs. */
function watchdogs() {
	let n = 0;

	for (let p in lsdir('/proc') ?? [])
		if (match(p, /^[0-9]+$/) && index(readfile(`/proc/${p}/stat`) ?? '', '(orbo-terminal)') >= 0)
			n++;

	return n;
}

const term = (method, args) => conn.call('orbo.terminal', method, args ?? {});

/* 1. install ─────────────────────────────────────────────────────────── */

const had = access('/usr/bin/ttyd', 'x');

if (!had)
	note(sh('apk add --no-scripts ttyd | tail -n 3'));

if (!access('/usr/bin/ttyd', 'x')) {
	note('ttyd is not in the feed for this image: skipping the terminal checks');
	exit(0);
}

check('the stock ttyd service is not running (nothing on 7681)', !length(listeners(7681)), listeners(7681));

if (!had)
	check('the stock ttyd service is not enabled', !length(sh('ls /etc/rc.d/ 2>/dev/null | grep ttyd')));

/* 2. open ───────────────────────────────────────────────────────────── */

const lan = conn.call('network.interface.lan', 'status')?.['ipv4-address']?.[0]?.address;
let s = term('open', { tls: false, host: lan });

check('open accepts the arguments the page sends (#310)', s != null, ubus.error());

check('open returns port 8890 and a secret path', s?.port == 8890 && match(s?.path ?? '', /^\/[0-9a-f]{32}\/$/), s);
check('open returns the LAN address', s?.address == lan, [s?.address, lan]);
check('ttyd listens on the LAN address only', sprintf('%J', listeners(8890)) == sprintf('%J', [lan]), listeners(8890));
check('the session file is 0600 in a 0700 directory',
	(stat('/tmp/orbo/terminal/session.json')?.mode & 0777) == 0600 && (stat('/tmp/orbo/terminal')?.mode & 0777) == 0700,
	sh('ls -la /tmp/orbo/terminal; ps w | grep -e ttyd -e orbo-terminal | grep -v grep; logread | grep orbo-terminal'));
check('the secret is not in the system log', index(sh('logread | grep orbo-terminal'), substr(s?.path ?? '/x', 1, 32)) < 0);

/* 3. auth ───────────────────────────────────────────────────────────── */

const base = `http://${lan}:8890`;

check('/ without the secret is 404', http_status(`${base}/`) == 404, http_status(`${base}/`));
check('a wrong secret is 404', http_status(`${base}/00000000000000000000000000000000/`) == 404);
check('the secret path serves ttyd', http_status(`${base}${s.path}`) == 200, http_status(`${base}${s.path}`));
check('the secret path without the trailing slash redirects or serves', index([200, 301, 302], http_status(`${base}${rtrim(s.path, '/')}`)) >= 0);

if (!socket) {
	note('ucode-mod-socket missing: no WebSocket checks');
}
else {
	const origin = `http://${lan}:8890`;
	let r = ws(lan, 8890, '/ws', origin);

	check('a WebSocket without the secret path is refused', index(r[1], ' 101 ') < 0, r[1]);
	r[0]?.close();

	r = ws(lan, 8890, `${s.path}ws`, null);
	check('a WebSocket without an Origin is refused (--check-origin)', index(r[1], ' 101 ') < 0, r[1]);
	r[0]?.close();

	r = ws(lan, 8890, `${s.path}ws`, 'http://evil.example');
	check('a WebSocket from another origin is refused', index(r[1], ' 101 ') < 0, r[1]);
	r[0]?.close();

	/* 4. one client, once ─────────────────────────────────────────────── */

	const first = ws(lan, 8890, `${s.path}ws`, origin);

	check('the secret path with the right origin upgrades (101)', index(first[1], ' 101 ') > 0, first[1]);

	const second = ws(lan, 8890, `${s.path}ws`, origin);

	check('a second client is refused (--max-clients 1, --once)', index(second[1], ' 101 ') < 0, second[1]);
	second[0]?.close();
	first[0]?.close();

	check('ttyd exits when the client leaves', wait_until(() => !length(listeners(8890)), 10), listeners(8890));
	check('the watchdog removes the session', wait_until(() => !access('/tmp/orbo/terminal/session.json'), 10));
}

/* 5. TLS, open again, close ─────────────────────────────────────────── */

s = term('open', { tls: true, host: lan });
check('open over TLS', s?.tls === true && length(listeners(8890)) == 1, s);

if (access('/lib/libustream-ssl.so') || access('/usr/lib/libustream-ssl.so'))
	check('ttyd answers over HTTPS on the secret path', http_status(`https://${lan}:8890${s.path}`) == 200);
else
	note('no libustream-ssl: HTTPS fetch not checked');

const old = s.path;

s = term('open', { tls: false });
check('open again: a new secret', s?.path != old, s);
check('open again: the old secret is gone', http_status(`${base}${old}`) == 404);
check('open again: one ttyd', length(split(trim(sh('pidof ttyd')), ' ')) == 1, sh('pidof ttyd'));

check('close stops ttyd', term('close')?.closed === true);
check('nothing listens on 8890 after close', wait_until(() => !length(listeners(8890)), 5), listeners(8890));
check('close with nothing open', term('close')?.closed === false);
check('the watchdog is gone', wait_until(() => !watchdogs(), 6), sh('ps w | grep orbo-terminal'));

/* 6. #284: a ttyd that ends at once ──────────────────────────────────── */

if (access('/usr/bin/orbo-ttyd')) {
	note('orbo-ttyd is installed: the early-exit check is skipped');
}
else {
	// What OpenWrt's ttyd does on snapshot (#271): a line in syslog, then exit 0. The stand-in also
	// writes to stderr (orbo-ttyd's lws logs there).
	sh("printf '#!/bin/sh\\necho \"stand-in: no loop\" >&2\\nlogger -t ttyd \"N: lws_context_destroy: initiated\"\\nexit 0\\n' > /usr/bin/orbo-ttyd; chmod 755 /usr/bin/orbo-ttyd");

	// Through uhttpd's /ubus on 8888, so the error body arrives: [status, body].
	const sid = conn.call('session', 'create', { timeout: 120 }).ubus_rpc_session;

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.terminal', '*']] });
	writefile('/tmp/orbo-term-req.json', sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, 'orbo.terminal', 'open', { tls: false }] }));

	const t0 = time();
	const out = sh("uclient-fetch -q -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-term-req.json http://127.0.0.1:8888/ubus");
	const took = time() - t0;
	let h = null;

	try { h = json(out)?.result; } catch (e) { h = out; }
	sh('rm -f /tmp/orbo-term-req.json');
	conn.call('session', 'destroy', { ubus_rpc_session: sid });

	const why = h?.[1]?.error?.message ?? '';

	check('a ttyd that ends at once: open fails (unknown)', h?.[0] == 9 && h?.[1]?.error?.kind == 'unknown', h);
	check('it fails without waiting the 3 s', took <= 3, took);
	check('the error has its stderr and its syslog line', index(why, 'stand-in: no loop') >= 0 && index(why, 'lws_context_destroy: initiated') >= 0, why);
	check('no install hint for orbo-ttyd itself', index(why, 'apk add') < 0, why);
	check('nothing left: no session, no kept log', !access('/tmp/orbo/terminal/session.json') && !length(filter(lsdir('/tmp/orbo/terminal') ?? [], (n) => match(n, /\.log$/))),
		lsdir('/tmp/orbo/terminal'));
	sh('rm -f /usr/bin/orbo-ttyd');
}

/* cleanup ───────────────────────────────────────────────────────────── */

if (!had) {
	note(sh('apk del ttyd | tail -n 2'));
	sh('rm -f /etc/config/ttyd /etc/config/ttyd.apk-new');
}

exit(failures ? 1 : 0);
