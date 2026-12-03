// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// reconnect token (#237): pure logic of the one-time token that lets the browser press Keep or Revert
// from the router's new address (bridge mode, a new LAN address), where it has no session.
// `orbo.apply reconnectToken` (the session that applied) issues it for the change set waiting for
// confirmation; `orbo.apply reconnect` (open to rpcd's `unauthenticated` group) checks it and keeps
// or reverts that change set. Only the SHA-256 of the token is stored, inside the confirming state
// of /var/run/orbo/apply.json, so it disappears with the change set. No I/O: the plugin passes the
// random bytes and the clock. Installed as /usr/share/ucode/orbo/reconnect.uc ('orbo.reconnect').

'use strict';

/** Wrong tokens before the stored one is burned (Keep/Revert then needs the applying session). */
const MAX_FAILS = 5;

const TOKEN = /^[0-9a-f]{32}$/;

const K = [
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

const M = 0xffffffff;

function rotr(x, n) {
	return ((x >> n) | (x << (32 - n))) & M;
}

/** SHA-256 of a byte string, as 64 hex digits (ucode has no digest module on a stock image). */
function sha256(msg) {
	const b = [];

	for (let i = 0; i < length(msg); i++)
		push(b, ord(msg, i));

	const bits = length(b) * 8;

	push(b, 0x80);

	while (length(b) % 64 != 56)
		push(b, 0);

	for (let i = 7; i >= 0; i--)
		push(b, (bits >> (i * 8)) & 0xff);

	const h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
	const w = [];

	for (let o = 0; o < length(b); o += 64) {
		for (let t = 0; t < 16; t++)
			w[t] = (b[o + 4 * t] << 24) | (b[o + 4 * t + 1] << 16) | (b[o + 4 * t + 2] << 8) | b[o + 4 * t + 3];

		for (let t = 16; t < 64; t++) {
			const s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >> 3);
			const s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >> 10);

			w[t] = (w[t - 16] + s0 + w[t - 7] + s1) & M;
		}

		let a = h[0], c1 = h[1], c2 = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];

		for (let t = 0; t < 64; t++) {
			const t1 = (hh + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & M & g)) + K[t] + w[t]) & M;
			const t2 = ((rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & c1) ^ (a & c2) ^ (c1 & c2))) & M;

			hh = g; g = f; f = e; e = (d + t1) & M;
			d = c2; c2 = c1; c1 = a; a = (t1 + t2) & M;
		}

		const v = [a, c1, c2, d, e, f, g, hh];

		for (let i = 0; i < 8; i++)
			h[i] = (h[i] + v[i]) & M;
	}

	return join('', map(h, (x) => sprintf('%08x', x)));
}

/**
 * Issues a token for the change set waiting in `s` (the apply state): `random` is 16 bytes from
 * /dev/urandom. Replaces an earlier token. Returns the token (32 hex digits), or null when nothing is
 * waiting or the bytes are short. The state keeps only the hash, the change set it is bound to
 * (`started`, monotonic) and the confirm deadline as its expiry.
 */
function issue(s, random) {
	if (s?.state != 'confirming' || type(random) != 'string' || length(random) < 16)
		return null;

	const token = hexenc(substr(random, 0, 16));

	s.reconnect = { hash: sha256(token), set: s.started, expires: s.deadline, fails: 0 };
	delete s.reconnect_locked;

	return token;
}

/**
 * Checks `token` against `s` at monotonic time `now` and updates `s`: 'ok' consumes the token (single
 * use); 'expired' and the MAX_FAILS-th 'invalid' delete it; other wrong tokens are counted. Returns
 * 'ok', 'invalid' (wrong, malformed, for another change set, or nothing waiting), 'expired' or
 * 'locked' (burned after too many wrong tokens).
 */
function check(s, token, now) {
	const r = s?.reconnect;

	if (s?.state != 'confirming' || type(r) != 'object')
		return s?.reconnect_locked ? 'locked' : 'invalid';

	if (r.set != s.started) {
		delete s.reconnect;
		return 'invalid';
	}

	if (now >= r.expires) {
		delete s.reconnect;
		return 'expired';
	}

	if (type(token) == 'string' && match(token, TOKEN) && sha256(token) == r.hash) {
		delete s.reconnect;
		return 'ok';
	}

	r.fails = (r.fails ?? 0) + 1;

	if (r.fails >= MAX_FAILS) {
		delete s.reconnect;
		s.reconnect_locked = true;
		return 'locked';
	}

	return 'invalid';
}

export { MAX_FAILS, sha256, issue, check };
