// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Two-step sign-in (#395): pure logic for router/ucode/orbo-twostep.uc and
// router/libexec/orbo-twostep, unit-tested on the host. TOTP (RFC 6238: SHA-1, 6 digits, 30 s, what
// every authenticator app supports), recovery codes, the wait after wrong codes, and the file they
// are kept in. The gate itself (rpcd's login sections) is in orbo.accounts.
//
// FILE (0600, never in UCI, a reply or a backup; router/upgrade/orbo-twostep.sh):
//   { v: 1, users: { <name>: { secret, last, since, salt, codes: [sha256(salt + code), …] } } }
//   secret  base32, as in the QR code     last  time step of the last code used: never again
// Installed as /usr/share/ucode/orbo/twostep.uc, imported as 'orbo.twostep'.

'use strict';

import * as A from 'orbo.accounts';

const FILE = '/etc/orbo/twostep.json';
const ACL_FILE = '/usr/share/rpcd/acl.d/orbo.json';
/** Session data of a session past its second step: the account's name, instead of `username`. */
const MARK = 'orbo_twostep';
/** Files that exist once NTP set the clock since the start: Orbo's hook, and dnsmasq's (as orbo.guestpass). */
const CLOCK = ['/var/run/orbo/clock', '/var/state/dnsmasqsec'];
const STEP = 30;
/** Time steps accepted before and after the current one (a clock half a minute off). */
const DRIFT = 1;
const RECOVERY_COUNT = 10;
const RECOVERY_LEN = 10;
/** Wrong codes before a wait, then 30 s doubling up to 15 minutes. */
const FREE_TRIES = 5;
const WAIT_MIN = 30;
const WAIT_MAX = 900;
/** An enrolment not confirmed after this many seconds is forgotten. */
const PENDING_TTL = 900;

const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
/** Crockford's base32: no i, l, o, u. */
const CODE32 = '0123456789abcdefghjkmnpqrstvwxyz';
const M32 = 0xffffffff;

function bytes32(...words) {
	let out = '';

	for (let w in words)
		out += chr((w >> 24) & 0xff, (w >> 16) & 0xff, (w >> 8) & 0xff, w & 0xff);

	return out;
}

/** SHA-1 of a byte string, as a 20-byte string. */
function sha1(msg) {
	const len = length(msg);
	let data = msg + '\x80';

	while (length(data) % 64 != 56)
		data += '\x00';

	data += bytes32((len * 8) >> 32, len * 8);

	let h0 = 0x67452301, h1 = 0xefcdab89, h2 = 0x98badcfe, h3 = 0x10325476, h4 = 0xc3d2e1f0;
	const w = [];

	for (let off = 0; off < length(data); off += 64) {
		for (let i = 0, j = off; i < 16; i++, j += 4)
			w[i] = (ord(data, j) << 24) | (ord(data, j + 1) << 16) | (ord(data, j + 2) << 8) | ord(data, j + 3);

		for (let i = 16; i < 80; i++) {
			const x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];

			w[i] = ((x << 1) | (x >> 31)) & M32;
		}

		let a = h0, b = h1, c = h2, d = h3, e = h4;

		for (let i = 0; i < 80; i++) {
			let f, k;

			if (i < 20) {
				f = (b & c) | ((b ^ M32) & d);
				k = 0x5a827999;
			}
			else if (i < 40) {
				f = b ^ c ^ d;
				k = 0x6ed9eba1;
			}
			else if (i < 60) {
				f = (b & c) | (b & d) | (c & d);
				k = 0x8f1bbcdc;
			}
			else {
				f = b ^ c ^ d;
				k = 0xca62c1d6;
			}

			const t = ((((a << 5) | (a >> 27)) & M32) + f + e + k + w[i]) & M32;

			e = d;
			d = c;
			c = ((b << 30) | (b >> 2)) & M32;
			b = a;
			a = t;
		}

		h0 = (h0 + a) & M32;
		h1 = (h1 + b) & M32;
		h2 = (h2 + c) & M32;
		h3 = (h3 + d) & M32;
		h4 = (h4 + e) & M32;
	}

	return bytes32(h0, h1, h2, h3, h4);
}

function hmac_sha1(key, msg) {
	if (length(key) > 64)
		key = sha1(key);

	let inner = '', outer = '';

	for (let i = 0; i < 64; i++) {
		const k = i < length(key) ? ord(key, i) : 0;

		inner += chr(k ^ 0x36);
		outer += chr(k ^ 0x5c);
	}

	return sha1(outer + sha1(inner + msg));
}

function b32enc(raw) {
	let out = '', acc = 0, bits = 0;

	for (let i = 0; i < length(raw); i++) {
		acc = ((acc << 8) | ord(raw, i)) & 0xffff;
		bits += 8;

		while (bits >= 5) {
			bits -= 5;
			out += substr(B32, (acc >> bits) & 31, 1);
		}
	}

	return bits ? out + substr(B32, (acc << (5 - bits)) & 31, 1) : out;
}

function b32dec(s) {
	let out = '', acc = 0, bits = 0;

	for (let i = 0; i < length(s); i++) {
		const v = index(B32, substr(s, i, 1));

		if (v < 0)
			return null;

		acc = ((acc << 5) | v) & 0xffff;
		bits += 5;

		if (bits >= 8) {
			bits -= 8;
			out += chr((acc >> bits) & 0xff);
		}
	}

	return out;
}

/** The 6 digits of time step `step`. `key`: the secret's bytes. */
function hotp(key, step) {
	const h = hmac_sha1(key, bytes32((step >> 32) & M32, step & M32)), o = ord(h, 19) & 15;
	const n = ((ord(h, o) & 0x7f) << 24) | (ord(h, o + 1) << 16) | (ord(h, o + 2) << 8) | ord(h, o + 3);

	return sprintf('%06d', n % 1000000);
}

/** The step near `now` whose code is `code`, or null. */
function find_step(key, code, now) {
	const cur = int(now / STEP);
	let hit = null;

	for (let s = cur - DRIFT; s <= cur + DRIFT; s++)
		if (hotp(key, s) == code)
			hit = s;

	return hit;
}

/**
 * Checks an app's code: { step } (to be stored as `last`) or { error: 'bad-code' | 'used' }.
 * `t`: { now, synced (a time server set the router's clock since it started), client (the browser's
 * time) }. The router's clock decides. Only while nothing has set it since the start is the browser's
 * time tried too: choosing the time does not help guessing a code (each is still one of a million),
 * and a code once used, or older than the last one used, stays refused.
 */
function check_totp(user, code, t) {
	const key = b32dec(user.secret ?? '');

	if (!length(key))
		return { error: 'bad-code' };

	let step = find_step(key, code, t.now), last = user.last ?? 0;

	// `last` far ahead of a clock that is right: it was stored with a wrong browser clock.
	if (t.synced && last > int(t.now / STEP) + DRIFT)
		last = 0;

	if ((step == null || step <= last) && !t.synced && type(t.client) == 'int' && t.client > 0)
		step = find_step(key, code, t.client) ?? step;

	if (step == null)
		return { error: 'bad-code' };

	return step > last ? { step } : { error: 'used' };
}

/** What was typed → { totp } or { recovery } (normalized), or null when it is neither. */
function parse_code(s) {
	if (type(s) != 'string' || length(s) > 64)
		return null;

	const c = lc(replace(s, /[ \t-]/g, ''));

	if (match(c, /^[0-9]{6}$/))
		return { totp: c };

	const r = replace(replace(c, /o/g, '0'), /[il]/g, '1');

	return length(r) == RECOVERY_LEN && match(r, /^[0-9a-hjkmnp-tv-z]+$/) ? { recovery: r } : null;
}

const hash_code = (salt, code) => hexenc(A.sha256(salt + code));

/** New recovery codes from `raw` random bytes: { shown: ['abcde-fghjk', …], salt, codes: [hashes] }. */
function recovery_codes(raw) {
	if (length(raw) != 16 + RECOVERY_COUNT * RECOVERY_LEN)
		die('short read of random bytes');

	const salt = hexenc(substr(raw, 0, 16)), shown = [], codes = [];

	for (let i = 0; i < RECOVERY_COUNT; i++) {
		let c = '';

		for (let j = 0; j < RECOVERY_LEN; j++)
			c += substr(CODE32, ord(raw, 16 + i * RECOVERY_LEN + j) & 31, 1);

		push(shown, substr(c, 0, 5) + '-' + substr(c, 5));
		push(codes, hash_code(salt, c));
	}

	return { shown, salt, codes };
}

const RANDOM_CODES = 16 + RECOVERY_COUNT * RECOVERY_LEN;

/** The codes left once `code` is used, or null when it is not one of them. */
function use_recovery(user, code) {
	const h = hash_code(user.salt ?? '', code), left = filter(user.codes ?? [], (x) => x != h);

	return length(left) < length(user.codes ?? []) ? left : null;
}

/** Seconds to wait after `n` wrong codes in a row. */
function wait_after(n) {
	if (n < FREE_TRIES)
		return 0;

	return min(WAIT_MIN << min(n - FREE_TRIES, 10), WAIT_MAX);
}

/** The otpauth:// address of the QR code. */
function uri(secret, username, hostname) {
	const esc = (s) => replace(s, /[^A-Za-z0-9._-]/g, (c) => {
		let out = '';

		for (let i = 0; i < length(c); i++)
			out += sprintf('%%%02X', ord(c, i));

		return out;
	});
	const issuer = esc(`Orbo ${hostname}`);

	return `otpauth://totp/${issuer}:${esc(username)}?secret=${secret}&issuer=${issuer}&algorithm=SHA1&digits=6&period=${STEP}`;
}

/** FILE's text → the database; an empty one when there is no file, null when it is damaged. */
function parse(text) {
	if (text == null)
		return { v: 1, users: {} };

	let db = null;

	try {
		db = json(text);
	}
	catch (e) {
		return null;
	}

	return type(db?.users) == 'object' ? db : null;
}

/**
 * Puts the gate of orbo.accounts on every login section of `username` (rpcd takes the first whose
 * password matches), or takes it off. `c`: a uci cursor; the caller commits. true when one changed.
 */
function set_gate(c, username, on) {
	const todo = [];

	c.foreach('rpcd', 'login', (s) => {
		if (s.username == username && A.is_gated(s.read) != on && !(on && A.gate_conflict(s.read, s.write)))
			push(todo, s);
	});

	for (let s in todo) {
		const own = (v) => type(v) == 'array' ? v : [];
		const l = on ? A.gate(own(s.read), own(s.write)) : { read: A.ungate(own(s.read), true), write: A.ungate(own(s.write), true) };

		for (let k in ['read', 'write']) {
			if (length(l[k]))
				c.set('rpcd', s['.name'], k, l[k]);
			else if (s[k] != null)
				c.delete('rpcd', s['.name'], k);
		}
	}

	return length(todo) > 0;
}

export {
	FILE, ACL_FILE, MARK, CLOCK, STEP, FREE_TRIES, PENDING_TTL, RECOVERY_COUNT, RANDOM_CODES,
	sha1, hmac_sha1, b32enc, b32dec, hotp, check_totp, parse_code, recovery_codes, use_recovery, wait_after, uri, parse,
	set_gate
};
