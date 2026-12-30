// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Terminal (#202): the pure logic (router/lib/orbo/terminal.uc: validation, ttyd's command line and
// its quoting, the LAN address, /proc/net/tcp, the watchdog's verdict), the rpcd plugin
// (router/ucode/orbo-terminal.uc) and the watchdog (router/libexec/orbo-terminal) against fake
// files, netifd, processes and the clock.

'use strict';

import { test, eq, ok, done } from 't';
import * as T from 'orbo.terminal';
import { sh_quote } from 'orbo.files';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const DIR = '/tmp/orbo/terminal';
const T0 = 1795350000;
const SECRET = '0123456789abcdef0011223344556677'; // the fake /dev/urandom read from its start
const ID = '0123456789abcdef';
const HEAD = '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n';
const tcp_line = (n, addr, port, st) => sprintf('   %d: %s:%04X 00000000:0000 %s 00000000:00000000 00:00000000 00000000     0        0 1234%d 1 0000000000000000 100 0 0 10 0\n', n, addr, port, st, n);
// 0.0.0.0:8888 and :8889 (uhttpd), 192.168.1.1:53 (dnsmasq)
const BASE_TCP = HEAD + tcp_line(0, '00000000', 8888, '0A') + tcp_line(1, '00000000', 8889, '0A') + tcp_line(2, '0101A8C0', 53, '0A');
const TTYD_TCP = BASE_TCP + tcp_line(3, '0101A8C0', 8890, '0A');

const LAN = { up: true, l3_device: 'br-lan', device: 'br-lan', 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }] };

/* ── pure logic ──────────────────────────────────────────────────────── */

const sess = (o) => ({
	id: ID, secret: SECRET, port: 8890, device: 'br-lan', tls: false, cert: null, key: null,
	shell: ['/bin/login', '-f', 'root'], ...(o ?? {}),
});

test('sh_quote: one word, single quotes escaped', () => {
	eq(sh_quote('a b'), "'a b'");
	eq(sh_quote("it's"), "'it'\\''s'");
	eq(sh_quote('$(reboot);`x`'), "'$(reboot);`x`'");
	eq(T.command(['/usr/bin/ttyd', 'titleFixed=Orbo terminal', "x'y"]), "'/usr/bin/ttyd' 'titleFixed=Orbo terminal' 'x'\\''y'");
});

test('issues: a good session has none', () => {
	eq(T.issues(sess()), {});
	eq(T.issues(sess({ tls: true, cert: '/etc/orbo/orbo.crt', key: '/etc/orbo/orbo.key' })), {});
});

test('issues: bad ids, secrets, ports, devices, files and shells', () => {
	eq(T.issues(sess({ id: 'xyz', secret: 'ABCDEF' })), { id: 'bad-value', secret: 'bad-value' });
	eq(T.issues(sess({ secret: SECRET + '0' })), { secret: 'bad-value' }, 'secret too long');
	eq(T.issues(sess({ secret: '0011223344556677889AABBCCDDEEFF0' })), { secret: 'bad-value' }, 'upper case');
	eq(T.issues(sess({ port: 80 })), { port: 'out-of-range' });
	eq(T.issues(sess({ port: '8890' })), { port: 'out-of-range' }, 'a string');
	eq(T.issues(sess({ device: 'br-lan;reboot' })), { interface: 'bad-value' });
	eq(T.issues(sess({ device: 'a-very-long-ifname' })), { interface: 'bad-value' }, 'over 15 characters');
	eq(T.issues(sess({ tls: 'yes' })), { tls: 'bad-value' });
	eq(T.issues(sess({ tls: true, cert: '/etc/orbo/orbo.crt', key: null })), { tls: 'not-found' });
	eq(T.issues(sess({ tls: true, cert: '/etc/orbo/../shadow', key: '/etc/orbo/orbo.key' })), { tls: 'not-found' });
	eq(T.issues(sess({ tls: true, cert: '/etc/orbo/a b.crt', key: '/etc/orbo/orbo.key' })), { tls: 'not-found' });
	eq(T.issues(sess({ shell: [] })), { shell: 'bad-value' });
	eq(T.issues(sess({ shell: ['ash'] })), { shell: 'bad-value' }, 'relative');
	eq(T.issues(null), { id: 'bad-value', secret: 'bad-value', port: 'out-of-range', interface: 'bad-value', tls: 'bad-value', shell: 'bad-value' });
});

test('argv: one client, once, LAN device, secret base path, origin check, writable', () => {
	eq(T.argv(sess()), [
		'/usr/bin/ttyd', '--port', '8890', '--interface', 'br-lan', '--base-path', `/${SECRET}`,
		'--once', '--max-clients', '1', '--check-origin', '--writable', '--debug', '3',
		'--client-option', 'disableLeaveAlert=true', '--client-option', 'titleFixed=Orbo terminal',
		'/bin/login', '-f', 'root',
	]);
});

test('argv: TLS with the certificate, before the command', () => {
	const a = T.argv(sess({ tls: true, cert: '/etc/orbo/orbo.crt', key: '/etc/orbo/orbo.key' }));

	eq(slice(a, -8), ['--ssl', '--ssl-cert', '/etc/orbo/orbo.crt', '--ssl-key', '/etc/orbo/orbo.key', '/bin/login', '-f', 'root']);
	ok(index(a, '--ssl') > index(a, '--writable'), 'after the options');
	ok(index(a, '--credential') < 0 && index(a, '-c') < 0, 'no basic auth (iframes cannot send it)');
	ok(index(a, '--url-arg') < 0, 'no arguments from the URL');
});

test('command: every argument quoted', () => {
	eq(T.command(T.argv(sess({ shell: ['/bin/ash', '-l'] }))),
		`'/usr/bin/ttyd' '--port' '8890' '--interface' 'br-lan' '--base-path' '/${SECRET}' '--once' '--max-clients' '1' ` +
		`'--check-origin' '--writable' '--debug' '3' '--client-option' 'disableLeaveAlert=true' ` +
		`'--client-option' 'titleFixed=Orbo terminal' '/bin/ash' '-l'`);
});

test('lan: device and first IPv4 address; null when down or without one', () => {
	eq(T.lan(LAN), { device: 'br-lan', address: '192.168.1.1' });
	eq(T.lan({ ...LAN, l3_device: null }), { device: 'br-lan', address: '192.168.1.1' }, 'device as fallback');
	eq(T.lan({ ...LAN, up: false }), null);
	eq(T.lan({ ...LAN, 'ipv4-address': [] }), null);
	eq(T.lan({ ...LAN, l3_device: 'br-lan $(x)' }), null);
	eq(T.lan(null), null);
});

const WWAN = { up: true, l3_device: 'phy0-sta0', device: 'phy0-sta0', 'ipv4-address': [{ address: '192.168.178.40', mask: 24 }] };

test('pick_ttyd (#284): Orbo\'s build first, then OpenWrt\'s, null without either', () => {
	eq(T.TTYDS, ['/usr/bin/orbo-ttyd', '/usr/bin/ttyd']);
	eq(T.pick_ttyd(() => true), '/usr/bin/orbo-ttyd');
	eq(T.pick_ttyd((p) => p == '/usr/bin/ttyd'), '/usr/bin/ttyd');
	eq(T.pick_ttyd(() => false), null);
});

test('argv and issues (#284): the session\'s ttyd; only a known one', () => {
	eq(T.argv(sess({ ttyd: '/usr/bin/orbo-ttyd' }))[0], '/usr/bin/orbo-ttyd');
	eq(T.argv(sess())[0], '/usr/bin/ttyd', 'sessions from before orbo-ttyd');
	eq(T.issues(sess({ ttyd: '/usr/bin/orbo-ttyd' })), {});
	eq(T.issues(sess({ ttyd: '/tmp/evil' })), { ttyd: 'bad-value' });
});

test('listen_on (#284): the LAN in router mode, the address the browser used in bridge mode', () => {
	const lan = { interface: 'lan', device: 'br-lan', address: '192.168.1.1' };
	const wwan = { interface: 'wwan', device: 'phy0-sta0', address: '192.168.178.40' };

	eq(T.listen_on({ bridge: false, lan: LAN, wwan: WWAN, host: '192.168.178.40' }), lan, 'router mode: never wwan');
	eq(T.listen_on({ bridge: false, lan: LAN, host: null }), lan);
	eq(T.listen_on({ bridge: false, lan: { ...LAN, up: false } }), null);
	// Bridge mode: br-lan is usually down (no carrier on the LAN ports).
	eq(T.listen_on({ bridge: true, lan: { ...LAN, up: false }, wwan: WWAN, host: '192.168.178.40' }), wwan);
	eq(T.listen_on({ bridge: true, lan: { ...LAN, up: false }, wwan: WWAN, host: 'orbo.lan' }), wwan, 'a name: wwan');
	eq(T.listen_on({ bridge: true, lan: LAN, wwan: WWAN, host: null }), wwan, 'wwan first');
	eq(T.listen_on({ bridge: true, lan: LAN, wwan: WWAN, host: '192.168.1.1' }), lan, 'the fallback address on a LAN port');
	eq(T.listen_on({ bridge: true, lan: LAN, wwan: { ...WWAN, 'ipv4-address': [] }, host: '192.168.178.40' }), lan, 'no lease yet');
	eq(T.listen_on({ bridge: true, lan: null, wwan: null }), null);
	eq(T.listen_on(null), null);
});

test('syslog_tail (#271): ttyd\'s lines since the session started, without Orbo\'s own', () => {
	const log = join('\n', [
		'Fri Dec  5 10:00:00 2026 [1795349990.120] user.notice ttyd: N: Listening on port: 7681',
		'Fri Dec  5 10:00:11 2026 [1795350001.100] user.notice ttyd: N: ttyd 1.7.7-unknown (libwebsockets 5.1.0-unknown)',
		'Fri Dec  5 10:00:11 2026 [1795350001.200] user.notice ttyd: N: elops_init_pt_uv: Using foreign event loop...',
		'Fri Dec  5 10:00:11 2026 [1795350001.300] user.notice ttyd: N: Listening on port: 8890',
		'Fri Dec  5 10:00:11 2026 [1795350001.400] user.notice orbo-terminal: ttyd did not start (pid 812)',
		'Fri Dec  5 10:00:11 2026 [1795350001.500] user.notice ttyd: N: lws_context_destroy: initiated',
		'',
	]);

	eq(T.syslog_tail(log, T0, 3), ['N: elops_init_pt_uv: Using foreign event loop...', 'N: Listening on port: 8890', 'N: lws_context_destroy: initiated']);
	eq(T.syslog_tail(log, T0 + 100, 3), [], 'nothing since');
	eq(T.syslog_tail('Fri Dec  5 10:00:11 2026 daemon.err ttyd[812]: ERROR on binding', T0, 3), ['ERROR on binding'], 'without -t: kept');
	eq(T.syslog_tail('garbage', T0, 3), []);
	eq(T.syslog_tail(null, T0, 3), []);
});

test('listening: addresses in LISTEN state on a port', () => {
	eq(T.listening(TTYD_TCP, 8890), ['192.168.1.1']);
	eq(T.listening(TTYD_TCP, 8888), ['0.0.0.0']);
	eq(T.listening(BASE_TCP, 8890), []);
	eq(T.listening(BASE_TCP + tcp_line(4, '0101A8C0', 8890, '01'), 8890), [], 'an established connection is not a listener');
	eq(T.listening(null, 8890), []);
	eq(T.listening(tcp_line(1, 'C0A80101', 8890, '0A'), 8890, true), ['192.168.1.1'], 'big endian (#403)');
});

test('ppid: from /proc/<pid>/stat, command names with spaces and parentheses', () => {
	eq(T.ppid('812 (ash) S 800 812 812 34816 812 4194560'), 800);
	eq(T.ppid('900 (my (odd) name) R 1 900 900 0'), 1);
	eq(T.ppid(''), null);
	eq(T.ppid(null), null);
});

test('verdict: no client within a minute, idle for 30 minutes', () => {
	const v = (o) => T.verdict({ now: T0 + 10, started: T0, connected: false, activity: null, connect_s: 60, idle_s: 1800, ...(o ?? {}) });

	eq(v(), null);
	eq(v({ now: T0 + 60 }), 'no-client');
	eq(v({ connected: true, activity: T0, now: T0 + 1799 }), null);
	eq(v({ connected: true, activity: T0, now: T0 + 1800 }), 'idle');
	eq(v({ connected: true, activity: T0 + 1000, now: T0 + 2000 }), null, 'recent activity');
	eq(v({ connected: true, activity: null, now: T0 + 1800 }), 'idle', 'from the start without activity');
});

test('view: where to connect and the limits; the secret only as the path', () => {
	eq(T.view({ ...sess(), address: '192.168.1.1', started: T0, connect_s: 60, idle_s: 1800 }),
		{ port: 8890, path: `/${SECRET}/`, tls: false, address: '192.168.1.1', expires: T0 + 60, idle_timeout: 1800 });
});

/* ── plugin and watchdog ─────────────────────────────────────────────── */

function router() {
	const F = {
		wall: T0,
		files: {
			'/proc/net/tcp': BASE_TCP,
			'/dev/urandom': '\x01\x23\x45\x67\x89\xab\xcd\xef\x00\x11\x22\x33\x44\x55\x66\x77\x88\x99\xaa\xbb\xcc\xdd\xee\xff',
			// DER, as px5g -der writes them (PEM key markers below are split, for CI's committed-key check): a certificate and a SEC1 EC key.
			'/etc/orbo/orbo.crt': '\x30\x82\x01\x0a\x30\x81\xb0\xa0\x03\x02\x01\x02',
			'/etc/orbo/orbo.key': '\x30\x77\x02\x01\x01\x04\x20\xaa\xbb\xcc',
		},
		dirs: {},
		exec: { '/usr/bin/ttyd': true, '/bin/login': true },
		uciconf: { uhttpd: { orbo: { '.type': 'uhttpd', cert: '/etc/orbo/orbo.crt', key: '/etc/orbo/orbo.key' } } },
		listings: { '/proc': ['1', 'self', '700'] },
		links: {},
		stats: {},
		system: [],
		lan: LAN,
		wwan: null,
		starts: true,	// ttyd comes up when the watchdog is launched
		nextpid: 800,
	};

	F.call = (obj, method) => method != 'status' ? null : obj == 'network.interface.lan' ? F.lan : obj == 'network.interface.wwan' ? F.wwan : null;

	return F;
}

global.FAKE = router();
global.ORBO_TERMINAL_TEST = true;
global.time = () => int(global.FAKE.wall);
global.sleep = (ms) => {
	global.FAKE.wall += ms / 1000.0;
	global.FAKE.tick?.();
};

function ttyd_up(pid, exe) {
	const F = global.FAKE;

	F.links[`/proc/${pid}/exe`] = exe ?? '/usr/bin/ttyd';
	F.files['/proc/net/tcp'] = F.tcp_up ?? TTYD_TCP;
	F.ttyd = pid;
}

function ttyd_down(pid) {
	const F = global.FAKE;

	delete F.links[`/proc/${pid}/exe`];
	F.files['/proc/net/tcp'] = BASE_TCP;
	F.ttyd = null;
}

global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	if (match(cmd, /^\/usr\/libexec\/orbo-terminal run [0-9a-f]{16} <\/dev\/null >\/dev\/null 2>&1 &$/)) {
		F.launched = match(cmd, /run ([0-9a-f]+)/)[1];

		// The plugin waits for the listener; stand in for the watchdog starting ttyd.
		if (F.starts === 'exits') {
			// #284: ttyd ended at once; the watchdog kept its log and removed its directory.
			F.files[`${DIR}/${F.launched}.log`] = 'stderr line\n';
			delete F.dirs[`${DIR}/${F.launched}`];
		}
		else if (F.starts)
			ttyd_up(F.nextpid);
		else
			F.files[`${DIR}/${F.launched}/ttyd.log`] = '[2026/12/03 10:00:00:0000] E: ERROR on binding fd 9 to port 8890 (-1 98)\n';
	}

	const run = match(cmd, /^('(\/usr\/bin\/(orbo-)?ttyd)' .*) <\/dev\/null >([^ ]+)\/ttyd.log 2>&1 & echo \$! >([^ ]+)\/pid$/);

	if (run) {
		F.ttyd_cmd = run[1];
		F.files[`${run[5]}/pid`] = `${F.nextpid}\n`;

		if (F.starts === 'exits')
			F.files[`${run[4]}/ttyd.log`] = '[2026/12/05 10:00:00:0000] N: lws_context_destroy: initiated\n';
		else
			ttyd_up(F.nextpid, run[2]);
	}

	const kill = match(cmd, /^kill (-9 )?([0-9]+) 2>\/dev\/null$/);

	if (kill && int(kill[2]) == F.ttyd)
		ttyd_down(F.ttyd);

	return 0;
};

const here = sourcepath(0, true);
const runner = loadfile(here + '/../../libexec/orbo-terminal')();
const api = loadfile(here + '/../../ucode/orbo-terminal.uc')()['orbo.terminal'];

/**
 * #310: what rpcd does before the plugin runs (rpcd ucode.c rpc_ucode_validate_call_args): an
 * argument missing from the method's `args` or of another type is refused with
 * UBUS_STATUS_INVALID_ARGUMENT and no body.
 */
function rpcd_check(method, args) {
	const sig = api[method].args ?? {};

	for (let k, v in args ?? {})
		if (!exists(sig, k) || type(v) != type(sig[k]))
			return { code: UBUS_STATUS_INVALID_ARGUMENT, data: null, rpcd: k };

	return null;
}

function call(method, args) {
	const refused = rpcd_check(method, args);

	if (refused)
		return refused;

	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => push(replies, { code: code ?? 0, data }),
	};
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

function reset() {
	global.FAKE = router();
}

test('open: ttyd missing → not-found package', () => {
	reset();
	delete global.FAKE.exec['/usr/bin/ttyd'];

	const r = call('open');

	eq([r.code, r.data.error.kind, r.data.error.fields], [4, 'not-found', { package: 'not-found' }]);
	eq(global.FAKE.system, [], 'nothing started');
});

test('open: a LAN without an IPv4 address → not-found interface', () => {
	reset();
	global.FAKE.lan = { ...LAN, 'ipv4-address': [] };

	const r = call('open');

	eq([r.code, r.data.error.fields], [4, { interface: 'not-found' }]);
});

test('open: tls must be a boolean; TLS needs Orbo\'s certificate', () => {
	reset();
	eq(call('open', { tls: 'yes' }), { code: 2, data: null, rpcd: 'tls' }, 'rpcd refuses it first');
	eq(api.open.call({ args: { tls: 'yes' }, reply: (d) => global.FAKE.reply = d }), null);
	eq(global.FAKE.reply.error.fields, { tls: 'bad-value' }, 'and the plugin too');

	delete global.FAKE.files['/etc/orbo/orbo.key'];
	eq(call('open', { tls: true }).data.error.fields, { tls: 'not-found' });
	eq(global.FAKE.system, [], 'nothing started');
});

test('open: port 8890 taken by something else → conflict', () => {
	reset();
	global.FAKE.files['/proc/net/tcp'] = BASE_TCP + tcp_line(5, '00000000', 8890, '0A');

	const r = call('open');

	eq([r.data.error.kind, r.data.error.fields], ['conflict', { port: 'exists' }]);
});

test('open: writes the session (0600), launches the watchdog, waits for the listener', () => {
	reset();

	const r = call('open');

	eq(r.code, 0);
	eq(r.data, { port: 8890, path: `/${SECRET}/`, tls: false, address: '192.168.1.1', expires: T0 + 60, idle_timeout: 1800 });
	eq(global.FAKE.launched, ID);

	const s = json(global.FAKE.files[`${DIR}/session.json`]);

	eq([s.id, s.secret, s.device, s.tls, s.shell, s.started], [ID, SECRET, 'br-lan', false, ['/bin/login', '-f', 'root'], T0]);
	eq(global.FAKE.perms[`${DIR}/session.json.tmp`], 0600);
	ok(index(global.FAKE.system[length(global.FAKE.system) - 1], 'logger -t orbo-terminal') == 0, 'logged to syslog');
	ok(index(global.FAKE.system[length(global.FAKE.system) - 1], SECRET) < 0, 'the secret is never logged');
});

test('open over HTTPS: TLS with the certificate of uhttpd.orbo', () => {
	reset();

	const r = call('open', { tls: true });

	eq([r.code, r.data.tls], [0, true]);

	const s = json(global.FAKE.files[`${DIR}/session.json`]);

	eq([s.cert, s.key], [`${DIR}/${ID}/tls.crt`, `${DIR}/${ID}/tls.key`], 'PEM copies of the DER files');
	ok(index(global.FAKE.files[s.cert], '-----BEGIN CERTIFICATE-----\nMIIBCjCBsKADAgEC\n') == 0, global.FAKE.files[s.cert]);
	ok(index(global.FAKE.files[s.key], '-----BEGIN EC PRIVATE' + ' KEY-----\n') == 0, global.FAKE.files[s.key]);
	eq([global.FAKE.perms[s.cert], global.FAKE.perms[s.key]], [0600, 0600]);
});

test('open over HTTPS: PEM files are used as they are; an unknown key format is not-found', () => {
	// Fake key material; the PEM markers are split so CI's committed-key check does not flag the fixture.
	reset();
	global.FAKE.files['/etc/orbo/orbo.crt'] = '-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n';
	global.FAKE.files['/etc/orbo/orbo.key'] = '-----BEGIN PRIVATE' + ' KEY-----\nMIIB\n-----END PRIVATE' + ' KEY-----\n';
	eq(call('open', { tls: true }).code, 0);

	const s = json(global.FAKE.files[`${DIR}/session.json`]);

	eq([s.cert, s.key], ['/etc/orbo/orbo.crt', '/etc/orbo/orbo.key']);

	reset();
	global.FAKE.files['/etc/orbo/orbo.key'] = 'garbage!';
	eq(call('open', { tls: true }).data.error.fields, { tls: 'not-found' });
});

test('der_key_label and pem', () => {
	eq(T.der_key_label('\x30\x77\x02\x01\x01\x04\x20\x00'), 'EC PRIVATE KEY');
	eq(T.der_key_label('\x30\x81\x87\x02\x01\x00\x30\x13\x06'), 'PRIVATE KEY');
	eq(T.der_key_label('\x30\x82\x04\xa4\x02\x01\x00\x02\x82\x01'), 'RSA PRIVATE KEY');
	eq(T.der_key_label('-----BEGIN'), null);
	eq(T.der_key_label(null), null);
	ok(T.is_pem('x\n-----BEGIN CERTIFICATE-----\n') && !T.is_pem('\x30\x82'), 'is_pem');
	eq(T.pem('abc', 'CERTIFICATE'), '-----BEGIN CERTIFICATE-----\nYWJj\n-----END CERTIFICATE-----\n');
	eq(split(T.pem(sprintf('%60s', ''), 'X'), '\n')[1], substr(b64enc(sprintf('%60s', '')), 0, 64), '64-character lines');
	eq(length(split(T.pem(sprintf('%60s', ''), 'X'), '\n')), 5);
});

test('open: without /bin/login the shell is ash -l', () => {
	reset();
	delete global.FAKE.exec['/bin/login'];
	call('open');
	eq(json(global.FAKE.files[`${DIR}/session.json`]).shell, ['/bin/ash', '-l']);
});

test('open: ttyd does not come up within 3 s → unknown with its log, session removed', () => {
	reset();
	global.FAKE.starts = false;

	const r = call('open');

	eq(r.data.error.kind, 'unknown');
	ok(index(r.data.error.message, 'ERROR on binding') >= 0, r.data.error.message);
	ok(global.FAKE.files[`${DIR}/session.json`] == null, 'session removed');
	ok(global.FAKE.wall - T0 >= 2.9 && global.FAKE.wall - T0 < 4, 'waited about 3 s');
});

test('open (#284): orbo-ttyd when installed; its path in the session', () => {
	reset();
	global.FAKE.exec['/usr/bin/orbo-ttyd'] = true;
	eq(call('open').code, 0);
	eq(json(global.FAKE.files[`${DIR}/session.json`]).ttyd, '/usr/bin/orbo-ttyd');

	reset();
	delete global.FAKE.exec['/usr/bin/ttyd'];
	global.FAKE.exec['/usr/bin/orbo-ttyd'] = true;
	eq(call('open').code, 0, 'orbo-ttyd alone');
	eq(json(global.FAKE.files[`${DIR}/session.json`]).ttyd, '/usr/bin/orbo-ttyd');
});

test('open (#284): bridge mode listens on the wwan address the browser uses', () => {
	reset();

	const F = global.FAKE;

	F.uciconf.network = { relay: { '.type': 'interface', proto: 'relay', network: ['lan', 'wwan'] } };
	F.lan = { ...LAN, up: false };
	F.wwan = WWAN;
	F.tcp_up = BASE_TCP + tcp_line(3, '28B2A8C0', 8890, '0A');	// 192.168.178.40

	const r = call('open', { host: '192.168.178.40' });

	eq([r.code, r.data.address], [0, '192.168.178.40']);
	eq(json(F.files[`${DIR}/session.json`]).device, 'phy0-sta0');
	ok(index(F.system[length(F.system) - 1], '(wwan, phy0-sta0') > 0, F.system[length(F.system) - 1]);

	reset();
	global.FAKE.lan = { ...LAN, up: false };
	eq(call('open', { host: '192.168.178.40' }).data.error.fields, { interface: 'not-found' }, 'router mode: the LAN only');
	eq(api.open.call({ args: { host: 42 }, reply: (d) => global.FAKE.reply = d }), null);
	eq(global.FAKE.reply.error.fields, { host: 'bad-value' }, 'host is checked again past rpcd');
});

test('open (#310): rpcd accepts the arguments the page sends (tls and host)', () => {
	eq(api.open.args, { tls: false, host: '' });
	eq(rpcd_check('open', { tls: true, host: '192.168.1.1' }), null);
	eq(rpcd_check('open', { tls: false, host: 'router.lan' }), null, 'a name');
	eq(rpcd_check('open', { tls: false, host: '' }), null);
	eq(rpcd_check('open', { tls: false, port: 1 })?.code, UBUS_STATUS_INVALID_ARGUMENT, 'an unknown one is refused');
	eq(rpcd_check('close', {}), null);
});

test('open (#310): bridge mode with the page\'s own arguments, any host the browser used', () => {
	const bridge = () => {
		reset();

		const F = global.FAKE;

		F.uciconf.network = { relay: { '.type': 'interface', proto: 'relay', network: ['lan', 'wwan'] } };
		F.lan = { ...LAN, l3_device: 'br-lan', up: false, 'ipv4-address': [{ address: '192.168.254.1', mask: 24 }] };
		F.wwan = { up: true, l3_device: 'phy1-sta0', device: 'phy1-sta0', 'ipv4-address': [{ address: '192.168.178.40', mask: 24 }] };
		F.tcp_up = BASE_TCP + tcp_line(3, '28B2A8C0', 8890, '0A');	// 192.168.178.40

		return F;
	};

	// The address, a name (router.lan, a mDNS name), an IPv6 literal's hostname, an empty one.
	for (let host in ['192.168.178.40', 'orbo.lan', '[fd00::1]', '']) {
		const F = bridge();
		const r = call('open', { tls: false, host });

		eq([r.code, r.data?.address], [0, '192.168.178.40'], host);
		eq(json(F.files[`${DIR}/session.json`]).device, 'phy1-sta0', host);
	}

	// HTTPS: the same, with Orbo's certificate.
	const F = bridge();

	eq(call('open', { tls: true, host: '192.168.178.40' }).code, 0, 'TLS');
	eq(json(F.files[`${DIR}/session.json`]).tls, true);
});

test('open (#284): ttyd ended at once → fails without waiting, with its log and its syslog lines', () => {
	reset();

	const F = global.FAKE;

	F.starts = 'exits';
	F.popen = (cmd) => index(cmd, 'logread -t -e ttyd') == 0 ? {
		out: 'Fri Dec  5 10:00:11 2026 [1795350000.300] user.notice ttyd: N: Listening on port: 8890\n' +
			'Fri Dec  5 10:00:11 2026 [1795350000.500] user.notice ttyd: N: lws_context_destroy: initiated\n',
		rc: 0,
	} : null;

	const r = call('open');

	eq(r.data.error.kind, 'unknown');
	ok(index(r.data.error.message, 'ttyd did not start: stderr line N: Listening on port: 8890 N: lws_context_destroy: initiated') == 0, r.data.error.message);
	ok(index(r.data.error.message, 'apk add orbo-ttyd') > 0, "OpenWrt's ttyd: the hint");
	eq(r.data.error.fields, { ttyd: 'stock' }, '#310: the page offers orbo-ttyd');
	ok(F.wall - T0 < 0.5, `did not wait (${F.wall - T0} s)`);
	ok(F.files[`${DIR}/${ID}.log`] == null, 'kept log read and removed');

	reset();
	global.FAKE.starts = 'exits';
	global.FAKE.exec['/usr/bin/orbo-ttyd'] = true;
	const own = call('open').data.error;

	ok(index(own.message, 'apk add') < 0, 'no hint with orbo-ttyd');
	eq(own.fields, null, 'no fields with orbo-ttyd');
});

test('watchdog (#284): ttyd ends at once → its log is kept for open', () => {
	reset();
	global.FAKE.starts = 'exits';
	global.FAKE.files[`${DIR}/session.json`] = sprintf('%J', {
		...sess({ ttyd: '/usr/bin/orbo-ttyd' }), address: '192.168.1.1', started: T0, connect_s: 60, idle_s: 1800,
	});

	eq(runner.main(ID), 0);
	ok(index(global.FAKE.ttyd_cmd, "'/usr/bin/orbo-ttyd' ") == 0, global.FAKE.ttyd_cmd);
	eq(global.FAKE.files[`${DIR}/${ID}.log`], '[2026/12/05 10:00:00:0000] N: lws_context_destroy: initiated\n');
	ok(index(join('\n', global.FAKE.system), 'ttyd did not start') >= 0, 'logged');
	ok(global.FAKE.files[`${DIR}/session.json`] == null, 'session removed');
});

test('watchdog: starts ttyd with the quoted command line, stops it when nobody connects', () => {
	reset();
	global.FAKE.starts = false;
	global.FAKE.files[`${DIR}/session.json`] = sprintf('%J', {
		...sess(), address: '192.168.1.1', started: T0, connect_s: 60, idle_s: 1800,
	});

	eq(runner.main(ID), 0);
	eq(global.FAKE.ttyd_cmd, T.command(T.argv(sess())));
	ok(global.FAKE.ttyd == null, 'ttyd stopped');
	ok(global.FAKE.wall - T0 >= 60 && global.FAKE.wall - T0 < 63, `after the connect deadline (${global.FAKE.wall - T0} s)`);
	ok(global.FAKE.files[`${DIR}/session.json`] == null, 'session removed');
	ok(global.FAKE.files[`${DIR}/${ID}/pid`] == null, 'pid file removed');
	ok(index(join('\n', global.FAKE.system), 'nobody connected') >= 0, 'logged');
});

test('watchdog: refuses a session that is not the current one, or a bad id', () => {
	reset();
	global.FAKE.files[`${DIR}/session.json`] = sprintf('%J', { ...sess(), started: T0, connect_s: 60, idle_s: 1800 });
	eq(runner.main('fedcba9876543210'), 1);
	eq(runner.main('../../etc'), 2);
	eq(global.FAKE.system, [], 'nothing started');
});

test('watchdog: a connected shell stays until 30 minutes without activity', () => {
	reset();
	global.FAKE.files[`${DIR}/session.json`] = sprintf('%J', { ...sess(), address: '192.168.1.1', started: T0, connect_s: 60, idle_s: 1800 });

	const F = global.FAKE;

	F.tick = () => {
		// A client connects after 5 s: ttyd forks login (pid 801) on /dev/pts/0; typing until T0 + 600.
		if (F.ttyd && F.wall >= T0 + 5 && F.files['/proc/801/stat'] == null) {
			F.files['/proc/801/stat'] = `801 (ash) S ${F.ttyd} 801 801 34816 801`;
			push(F.listings['/proc'], '801');
			F.links['/proc/801/fd/0'] = '/dev/pts/0';
		}

		if (F.files['/proc/801/stat'])
			F.stats['/dev/pts/0'] = { type: 'char', atime: int(min(F.wall, T0 + 600)), mtime: T0 + 5 };
	};

	eq(runner.main(ID), 0);
	ok(F.ttyd == null, 'ttyd stopped');
	ok(F.wall - T0 >= 2400 && F.wall - T0 < 2404, `30 minutes after the last input (${F.wall - T0} s)`);
	ok(index(join('\n', F.system), 'after being idle') >= 0, 'logged');
});

test('watchdog: ttyd exits on its own when the client leaves (--once)', () => {
	reset();
	global.FAKE.files[`${DIR}/session.json`] = sprintf('%J', { ...sess(), started: T0, connect_s: 60, idle_s: 1800 });

	const F = global.FAKE;

	F.tick = () => {
		if (F.ttyd && F.wall >= T0 + 20)
			ttyd_down(F.ttyd);
	};

	eq(runner.main(ID), 0);
	ok(F.wall - T0 < 23, 'done right after');
	ok(F.files[`${DIR}/session.json`] == null, 'session removed');
	ok(index(join('\n', F.system), 'kill') < 0, 'nothing to kill');
});

test('close: stops ttyd; the watchdog then ends without touching a newer session', () => {
	reset();

	const F = global.FAKE;

	eq(call('open').code, 0);
	// The watchdog wrote ttyd's pid.
	F.files[`${DIR}/${ID}/pid`] = `${F.ttyd}\n`;

	eq(call('close').data, { closed: true });
	ok(F.ttyd == null, 'ttyd stopped');
	ok(F.files[`${DIR}/session.json`] == null, 'session removed');
	eq(call('close').data, { closed: false }, 'nothing left to close');
});

test('close (#339): a young session whose pid is still the forked shell is stopped too', () => {
	reset();

	let F = global.FAKE;

	eq(call('open').code, 0);
	F.files[`${DIR}/${ID}/pid`] = `${F.ttyd}\n`;
	// Not exec'd yet: the pid runs busybox.
	F.links[`/proc/${F.ttyd}/exe`] = '/bin/busybox';

	const pid = F.ttyd;

	eq(call('close').data, { closed: true });
	ok(F.links[`/proc/${pid}/exe`] == null, 'killed');
	ok(index(join('\n', F.system), `kill ${pid} `) >= 0, 'kill sent');

	// Past the grace, a pid running something else is never killed (a reused pid).
	reset();
	F = global.FAKE;
	eq(call('open').code, 0);
	F.files[`${DIR}/${ID}/pid`] = `${F.ttyd}\n`;
	F.links[`/proc/${F.ttyd}/exe`] = '/bin/busybox';
	F.wall += 30;
	F.system = [];
	eq(call('close').data, { closed: true });
	ok(index(join('\n', F.system), 'kill') < 0, 'nothing killed');
});

test('open twice: the first ttyd is stopped before the second starts', () => {
	reset();

	const F = global.FAKE;

	eq(call('open').code, 0);
	F.files[`${DIR}/${ID}/pid`] = `${F.ttyd}\n`;

	const first = F.ttyd;

	F.nextpid = 900;
	F.files['/dev/urandom'] = '\xfe\xdc\xba\x98\x76\x54\x32\x10' + substr(F.files['/dev/urandom'], 8);
	eq(call('open').code, 0);
	ok(F.links[`/proc/${first}/exe`] == null, 'first ttyd stopped');
	eq(F.ttyd, 900);
	eq(json(F.files[`${DIR}/session.json`]).id, 'fedcba9876543210');
});

done();
