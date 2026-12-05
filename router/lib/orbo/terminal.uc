// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic for `orbo.terminal` (#202): a root shell in the browser through ttyd, started for one
// session at a time. Validation, which ttyd, its command line and its shell quoting, the address to
// listen on (from netifd; bridge mode #284), listening sockets from /proc/net/tcp, ttyd's lines in the
// system log, the watchdog's verdict and the API view. No file or process access here;
// router/ucode/orbo-terminal.uc and router/libexec/orbo-terminal do that.

'use strict';

const DIR = '/tmp/orbo/terminal';
/** OpenWrt's ttyd package. */
const TTYD = '/usr/bin/ttyd';
/**
 * #284: the ttyds Orbo runs, the first installed one: Orbo's build `orbo-ttyd` (its libwebsockets
 * linked in) before OpenWrt's, which exits at once against snapshot's libwebsockets 5.1 (#271).
 */
const TTYDS = ['/usr/bin/orbo-ttyd', TTYD];
/** Fixed, next to Orbo's 8888/8889: Firefox keeps a certificate exception per host and port. */
const PORT = 8890;
/** The browser must connect within this many seconds, or ttyd is stopped. */
const CONNECT_S = 60;
/** A connected shell without input or output for this long is stopped. */
const IDLE_S = 1800;
/** How often the watchdog looks, ms. */
const TICK_MS = 2000;
/** How long `open` waits for ttyd to listen, ms. */
const START_MS = 3000;

function sh_quote(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
}

function valid_hex(s, n) {
	return type(s) == 'string' && length(s) == n && !!match(s, /^[0-9a-f]+$/);
}

/** A Linux interface name (IFNAMSIZ 16, NUL included). */
function valid_device(d) {
	return type(d) == 'string' && !!match(d, /^[A-Za-z0-9_.-]{1,15}$/);
}

/** An absolute file path without `..`, spaces or shell characters. */
function valid_file(p) {
	return type(p) == 'string' && length(p) <= 255 && !!match(p, /^\/[A-Za-z0-9._\/-]+$/) &&
		!match(p, /(^|\/)\.\.?(\/|$)/);
}

/** #284: the ttyd to run, the first of TTYDS `can_run(path)` accepts; null when none is installed. */
function pick_ttyd(can_run) {
	for (let p in TTYDS)
		if (can_run(p))
			return p;

	return null;
}

/** Problems with a session before ttyd is started: { field: code }, empty when fine. */
function issues(o) {
	const out = {};

	// #284: sessions written before orbo-ttyd have no `ttyd` (OpenWrt's).
	if (o?.ttyd != null && index(TTYDS, o.ttyd) < 0)
		out.ttyd = 'bad-value';

	if (!valid_hex(o?.id, 16))
		out.id = 'bad-value';

	if (!valid_hex(o?.secret, 32))
		out.secret = 'bad-value';

	if (type(o?.port) != 'int' || o.port < 1024 || o.port > 65535)
		out.port = 'out-of-range';

	if (!valid_device(o?.device))
		out.interface = 'bad-value';

	if (type(o?.tls) != 'bool')
		out.tls = 'bad-value';
	else if (o.tls && (!valid_file(o.cert) || !valid_file(o.key)))
		out.tls = 'not-found';

	if (type(o?.shell) != 'array' || !length(o.shell) || !valid_file(o.shell[0]))
		out.shell = 'bad-value';

	return out;
}

/**
 * ttyd's argument list. One client (`--max-clients 1`), which ends the process when it leaves
 * (`--once`); only on the LAN device; requests outside the secret base path get 404 and WebSocket
 * upgrades elsewhere are refused; WebSockets from another origin are refused (`--check-origin`).
 */
function argv(o) {
	const a = [
		o.ttyd ?? TTYD,
		'--port', `${o.port}`,
		'--interface', o.device,
		'--base-path', `/${o.secret}`,
		'--once',
		'--max-clients', '1',
		'--check-origin',
		'--writable',
		'--debug', '3',
		'--client-option', 'disableLeaveAlert=true',
		'--client-option', 'titleFixed=Orbo terminal',
	];

	if (o.tls)
		push(a, '--ssl', '--ssl-cert', o.cert, '--ssl-key', o.key);

	return [...a, ...o.shell];
}

/** One shell word per argument. */
function command(list) {
	return join(' ', map(list, sh_quote));
}

function valid_ipv4(s) {
	return type(s) == 'string' && !!match(s, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/);
}

/** `network.interface.<name> status` → { device, address } (first IPv4), null when down or without one. */
function iface(st) {
	const device = st?.l3_device ?? st?.device;
	const address = st?.['ipv4-address']?.[0]?.address;

	if (!st?.up || !valid_device(device) || !valid_ipv4(address))
		return null;

	return { device, address };
}

/** The LAN's `iface`. */
const lan = iface;

/**
 * #284: where ttyd listens, { interface, device, address }, or null. `c`: { bridge, lan, wwan, host }:
 * bridge mode (#232, wan.uc is_bridge), the `status` of network.interface.lan and .wwan, and the IPv4
 * address the browser reached Orbo on (the page's host, when it is one). In router mode the LAN. In
 * bridge mode the LAN is the fallback subnet on the LAN ports, usually down, and the router is reached
 * at its `wwan` lease on the box's network (whose zone accepts input in bridge mode): the `wwan`
 * address, or the LAN's when that is the one the browser used or `wwan` has none. Never WAN.
 */
function listen_on(c) {
	const cands = [];

	if (c?.bridge) {
		const w = iface(c.wwan);

		if (w)
			push(cands, { interface: 'wwan', ...w });
	}

	const l = iface(c?.lan);

	if (l)
		push(cands, { interface: 'lan', ...l });

	if (valid_ipv4(c?.host))
		for (let x in cands)
			if (x.address == c.host)
				return x;

	return cands[0] ?? null;
}

/** /proc/net/tcp → the IPv4 addresses listening on `port` (state 0A), dotted. */
function listening(text, port) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		const m = match(l, /^ *[0-9]+: ([0-9A-F]{8}):([0-9A-F]{4}) [0-9A-F]{8}:[0-9A-F]{4} 0A /);

		if (!m || hex(m[2]) != port)
			continue;

		// The kernel prints the address in host byte order: little endian on arm64 and x86.
		const h = m[1];

		push(out, join('.', [hex(substr(h, 6, 2)), hex(substr(h, 4, 2)), hex(substr(h, 2, 2)), hex(substr(h, 0, 2))]));
	}

	return out;
}

const FACILITY = /(^| )(kern|user|mail|daemon|auth|syslog|lpr|news|uucp|cron|authpriv|ftp|local[0-7])\.[a-z]+ (kernel: )?(.*)$/;

/**
 * #271: ttyd's own lines in `logread -t -e ttyd` (OpenWrt's ttyd logs to syslog, not stderr), logged
 * at or after `since` (Unix s; logread -t adds `[<s>.<ms>]`, lines without it are kept), without
 * Orbo's own (orbo-terminal); the last `n` messages, without the date, facility and tag.
 */
function syslog_tail(text, since, n) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		const m = match(l, FACILITY);

		if (!m)
			continue;

		const ts = match(l, /\[([0-9]+)\.[0-9]+\] /);

		if (ts && since != null && int(ts[1]) < since)
			continue;

		const tag = match(m[4], /^([^ :]*): (.*)$/);

		if (tag && match(tag[1], /^orbo-terminal/))
			continue;

		const msg = trim(tag ? tag[2] : m[4]);

		if (msg != '')
			push(out, msg);
	}

	return slice(out, -(n ?? 3));
}

/** The parent pid in /proc/<pid>/stat (the 4th field, after the command name in parentheses). */
function ppid(stat) {
	const m = match(stat ?? '', /\) [A-Za-z] ([0-9]+) /);

	return m ? int(m[1]) : null;
}

/**
 * Whether the watchdog stops ttyd now: 'no-client' when nobody connected within connect_s,
 * 'idle' when the connected shell's terminal had no input or output for idle_s; null to keep it.
 */
function verdict(s) {
	if (!s.connected)
		return s.now - s.started >= s.connect_s ? 'no-client' : null;

	return s.now - (s.activity ?? s.started) >= s.idle_s ? 'idle' : null;
}

/* ── TLS: Orbo's certificate is DER (px5g -der); ttyd (OpenSSL) reads PEM ───────────── */

function is_pem(s) {
	return type(s) == 'string' && index(s, '-----BEGIN ') >= 0;
}

/**
 * The PEM label of a DER private key: SEC1 `EC PRIVATE KEY` (version 1), PKCS#8 `PRIVATE KEY`
 * (version 0, then the algorithm SEQUENCE) or PKCS#1 `RSA PRIVATE KEY` (version 0, then INTEGERs).
 */
function der_key_label(der) {
	if (type(der) != 'string' || length(der) < 8 || ord(der, 0) != 0x30)
		return null;

	// Skip the outer SEQUENCE header (short or long form length).
	let i = 2, l = ord(der, 1);

	if (l & 0x80)
		i += l & 0x7f;

	if (ord(der, i) != 0x02 || ord(der, i + 1) != 1)
		return null;

	const version = ord(der, i + 2), next = ord(der, i + 3);

	if (version == 1)
		return 'EC PRIVATE KEY';

	if (version == 0 && next == 0x30)
		return 'PRIVATE KEY';

	if (version == 0 && next == 0x02)
		return 'RSA PRIVATE KEY';

	return null;
}

/** DER bytes as PEM with `label`, base64 in 64-character lines. */
function pem(der, label) {
	const b = b64enc(der);
	const lines = [];

	for (let i = 0; i < length(b); i += 64)
		push(lines, substr(b, i, 64));

	return `-----BEGIN ${label}-----\n${join('\n', lines)}\n-----END ${label}-----\n`;
}

/** What `open` returns: where the browser connects, and the limits. */
function view(sess) {
	return {
		port: sess.port,
		path: `/${sess.secret}/`,
		tls: sess.tls,
		address: sess.address,
		expires: sess.started + sess.connect_s,
		idle_timeout: sess.idle_s,
	};
}

export {
	DIR, TTYD, TTYDS, PORT, CONNECT_S, IDLE_S, TICK_MS, START_MS,
	sh_quote, valid_hex, valid_device, valid_file, valid_ipv4, pick_ttyd, issues, argv, command, iface, lan, listen_on,
	listening, syslog_tail, ppid, verdict, view,
	is_pem, der_key_label, pem
};
