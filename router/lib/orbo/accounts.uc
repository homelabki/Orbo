// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// accounts (#257): pure helpers for router/ucode/orbo-accounts.uc, unit-tested on the host.
//
// Accounts are rpcd `login` sections in /etc/config/rpcd, exactly what LuCI signs in with:
//   config login
//     option username 'alice'
//     option password '$5$rounds=…$salt$hash'   (or '$p$<user>': the /etc/shadow entry of <user>)
//     list read '*'
//     list write '*'
// rpcd matches `username`, checks `password` with crypt(3) and grants every ACL group whose name
// matches a `read` / `write` pattern (fnmatch, `!` negates). So an account made here signs in to
// LuCI with the same rights, and one made by hand for LuCI shows up here.
//
// Roles: admin = read '*' + write '*' (root's default); read-only = read '*' and no write list;
// family (#263) = read 'orbo-family' + write 'orbo-family' (router/acl/orbo.json: the Parental
// status and pausing / resuming a group, nothing else, in Orbo and in LuCI alike).
// Anything else (made by hand) is `custom`: shown, never rewritten unless the user picks a role.
// Passwords are stored as SHA-256 crypt ($5$, musl's crypt verifies it), computed here in ucode:
// OpenWrt has no mkpasswd and `uhttpd -m` neither salts nor keeps the password out of argv.

'use strict';

const USERNAME = /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$/;
const ROLES = ['admin', 'readonly', 'family'];
/** family (#263): the ACL group of the family role. */
const FAMILY = 'orbo-family';
const PASSWORD_MIN = 10;
/** musl's crypt refuses keys over 256 bytes. */
const PASSWORD_MAX = 256;
/** sha256-crypt rounds: musl's minimum is 1000; ucode is slow, this keeps a save under a second or two. */
const ROUNDS = 1000;

/* ── SHA-256 (32-bit words in ucode's 64-bit integers) ─────────────────── */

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
const M32 = 0xffffffff;
const ZEROS = '\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' +
	'\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' +
	'\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' +
	'\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00';

/** Padding for a message of `len` bytes (0x80, zeros, 64-bit big-endian bit length). */
function padding(len) {
	const zeros = (64 - ((len + 9) % 64)) % 64, bits = len * 8;

	return '\x80' + substr(ZEROS, 0, zeros) +
		chr(0, 0, 0, (bits >> 32) & 0xff, (bits >> 24) & 0xff, (bits >> 16) & 0xff, (bits >> 8) & 0xff, bits & 0xff);
}

/**
 * SHA-256 of a byte string, as a 32-byte string, in ucode: only when ucode-mod-digest is missing.
 * Rotations are written out: a function call per rotation made it several times slower.
 */
function sha256_soft(msg) {
	const data = msg + padding(length(msg)), n = length(data);
	let h0 = 0x6a09e667, h1 = 0xbb67ae85, h2 = 0x3c6ef372, h3 = 0xa54ff53a;
	let h4 = 0x510e527f, h5 = 0x9b05688c, h6 = 0x1f83d9ab, h7 = 0x5be0cd19;
	const w = [];

	for (let off = 0; off < n; off += 64) {
		for (let i = 0, j = off; i < 16; i++, j += 4)
			w[i] = (ord(data, j) << 24) | (ord(data, j + 1) << 16) | (ord(data, j + 2) << 8) | ord(data, j + 3);

		for (let i = 16; i < 64; i++) {
			const x = w[i - 15], y = w[i - 2];

			w[i] = (w[i - 16] + w[i - 7] +
				((((x >> 7) | (x << 25)) ^ ((x >> 18) | (x << 14)) ^ (x >> 3)) & M32) +
				((((y >> 17) | (y << 15)) ^ ((y >> 19) | (y << 13)) ^ (y >> 10)) & M32)) & M32;
		}

		let a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7, t1;

		for (let i = 0; i < 64; i++) {
			t1 = (h + ((((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))) & M32) +
				((e & f) ^ ((e ^ M32) & g)) + K[i] + w[i]) & M32;
			h = g; g = f; f = e;
			e = (d + t1) & M32;
			d = c; c = b; b = a;
			a = (t1 + ((((b >> 2) | (b << 30)) ^ ((b >> 13) | (b << 19)) ^ ((b >> 22) | (b << 10))) & M32) +
				((b & c) ^ (b & d) ^ (c & d))) & M32;
		}

		h0 = (h0 + a) & M32; h1 = (h1 + b) & M32; h2 = (h2 + c) & M32; h3 = (h3 + d) & M32;
		h4 = (h4 + e) & M32; h5 = (h5 + f) & M32; h6 = (h6 + g) & M32; h7 = (h7 + h) & M32;
	}

	return chr(
		(h0 >> 24) & 0xff, (h0 >> 16) & 0xff, (h0 >> 8) & 0xff, h0 & 0xff,
		(h1 >> 24) & 0xff, (h1 >> 16) & 0xff, (h1 >> 8) & 0xff, h1 & 0xff,
		(h2 >> 24) & 0xff, (h2 >> 16) & 0xff, (h2 >> 8) & 0xff, h2 & 0xff,
		(h3 >> 24) & 0xff, (h3 >> 16) & 0xff, (h3 >> 8) & 0xff, h3 & 0xff,
		(h4 >> 24) & 0xff, (h4 >> 16) & 0xff, (h4 >> 8) & 0xff, h4 & 0xff,
		(h5 >> 24) & 0xff, (h5 >> 16) & 0xff, (h5 >> 8) & 0xff, h5 & 0xff,
		(h6 >> 24) & 0xff, (h6 >> 16) & 0xff, (h6 >> 8) & 0xff, h6 & 0xff,
		(h7 >> 24) & 0xff, (h7 >> 16) & 0xff, (h7 >> 8) & 0xff, h7 & 0xff);
}

let native;

try {
	native = require('digest').sha256;
}
catch (e) {}

/**
 * SHA-256 of a byte string, as a 32-byte string. Native (ucode-mod-digest, a dependency of orbo): the
 * 1000 rounds of one password took 39 s in ucode on a 32-bit MIPS CPU, over rpcd's 30 s limit (#403).
 */
function sha256(msg) {
	return native ? hexdec(native(msg)) : sha256_soft(msg);
}

/* ── SHA-256 crypt (Drepper, "Unix crypt using SHA-256 and SHA-512") ──── */

const B64 = './0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

/** `n` bytes of `block` repeated (block is 32 bytes). */
function stretch(block, n) {
	let out = '';

	while (length(out) + 32 <= n)
		out += block;

	return out + substr(block, 0, n - length(out));
}

function b64_24(b2, b1, b0, n) {
	let w = (b2 << 16) | (b1 << 8) | b0, out = '';

	for (let i = 0; i < n; i++) {
		out += substr(B64, w & 0x3f, 1);
		w >>= 6;
	}

	return out;
}

/**
 * crypt(3) `$5$` hash of `key` with `salt` (up to 16 characters of [./0-9A-Za-z]) and `rounds`
 * (default 5000, written as `rounds=N$` when not the default).
 */
function sha256_crypt(key, salt, rounds) {
	rounds ??= 5000;
	salt = substr(salt, 0, 16);

	const kl = length(key), sl = length(salt);
	const B = sha256(key + salt + key);
	let a = key + salt + stretch(B, kl);

	for (let n = kl; n > 0; n >>= 1)
		a += (n & 1) ? B : key;

	const A = sha256(a);
	let dp = '';

	for (let i = 0; i < kl; i++)
		dp += key;

	const P = stretch(sha256(dp), kl);
	let ds = '';

	for (let i = 0; i < 16 + ord(A, 0); i++)
		ds += salt;

	const S = stretch(sha256(ds), sl);
	let C = A;

	for (let i = 0; i < rounds; i++) {
		let c = (i & 1) ? P : C;

		if (i % 3)
			c += S;

		if (i % 7)
			c += P;

		c += (i & 1) ? C : P;
		C = sha256(c);
	}

	const o = (i) => ord(C, i);
	let out = b64_24(o(0), o(10), o(20), 4) + b64_24(o(21), o(1), o(11), 4) + b64_24(o(12), o(22), o(2), 4) +
		b64_24(o(3), o(13), o(23), 4) + b64_24(o(24), o(4), o(14), 4) + b64_24(o(15), o(25), o(5), 4) +
		b64_24(o(6), o(16), o(26), 4) + b64_24(o(27), o(7), o(17), 4) + b64_24(o(18), o(28), o(8), 4) +
		b64_24(o(9), o(19), o(29), 4) + b64_24(0, o(31), o(30), 3);

	return `$5$${rounds == 5000 ? '' : `rounds=${rounds}$`}${salt}$${out}`;
}

/** 16 salt characters from `raw` random bytes (at least 12). */
function salt_from(raw) {
	let out = '';

	for (let i = 0; i + 2 < length(raw) && length(out) < 16; i += 3)
		out += b64_24(ord(raw, i), ord(raw, i + 1), ord(raw, i + 2), 4);

	return out;
}

/** The hash stored for a new password; `raw` = 12 random bytes. */
function hash_password(pw, raw) {
	return sha256_crypt(pw, salt_from(raw), ROUNDS);
}

/* ── rpcd login sections ────────────────────────────────────────────────── */

function as_list(v) {
	if (v == null)
		return [];

	return type(v) == 'array' ? v : [v];
}

/** Role of a login from its ACL lists: admin, readonly, family, or custom. */
function role_of(read, write) {
	read = as_list(read);
	write = as_list(write);

	const all = (l) => ('*' in l) && !length(filter(l, (p) => substr(p, 0, 1) == '!'));

	if (all(read) && all(write))
		return 'admin';

	if (all(read) && !length(write))
		return 'readonly';

	const only = (l) => length(l) == 1 && l[0] == FAMILY;

	if (only(read) && only(write))
		return 'family';

	return 'custom';
}

/** ACL lists for a role. */
function lists_for(role) {
	if (role == 'family')
		return { read: [FAMILY], write: [FAMILY] };

	return role == 'admin' ? { read: ['*'], write: ['*'] } : { read: ['*'], write: null };
}

/** How the password is kept: shadow ($p$<user>), hash (crypt), or none (rpcd lets anyone in). */
function password_kind(pw) {
	if (type(pw) != 'string' || pw == '' || pw == '!' || pw == 'x')
		return 'none';

	return substr(pw, 0, 3) == '$p$' ? 'shadow' : 'hash';
}

/* ── two-step sign-in (#395): the gate on a login section ────────────────── */

// An account with two-step sign-in keeps its lists and gets three more entries: `!orbo` and
// `!orbo-family` (rpcd checks negations first), so the password alone opens a session without any
// of Orbo's groups, in Orbo and in LuCI alike, and `orbo-twostep`, the group that may only check a
// code (router/ucode/orbo-twostep.uc then grants the groups to that session).
/** Orbo's groups behind the code: every group of router/acl/orbo.json but the two open ones. */
const GATED = ['orbo', 'orbo-family'];
const GATE = map(GATED, (g) => '!' + g);
const TWOSTEP = 'orbo-twostep';

/** rpcd reads `list` options only: a string `option read` grants nothing. */
const lists = (v) => type(v) == 'array' ? v : [];

function is_gated(read) {
	return (GATE[0] in lists(read)) && (TWOSTEP in lists(read));
}

/** The account's own list, without the gate (untouched when there is no gate). */
function ungate(list, gated) {
	return gated ? filter(as_list(list), (p) => !(p in GATE) && p != TWOSTEP) : as_list(list);
}

/** { read, write } to store for an account whose own lists are `read` and `write` (null = no list). */
function gate(read, write) {
	return {
		read: [...as_list(read), ...GATE, TWOSTEP],
		write: length(as_list(write)) ? [...as_list(write), ...GATE] : null,
	};
}

/** Lists that already name the gate's entries (made by hand): two-step could not be undone safely. */
function gate_conflict(read, write) {
	return length(filter([...as_list(read), ...as_list(write)], (p) => (p in GATE) || p == TWOSTEP)) > 0;
}

/** rpcd's own check (rpc_login_test_permission): may lists `l` = { read, write } use `group`? */
function permits(l, perm, group) {
	const pats = lists(l[perm]);

	for (let p in pats)
		if (substr(p, 0, 1) == '!' && wildcard(group, ltrim(substr(p, 1))))
			return false;

	for (let p in pats)
		if (p != '' && substr(p, 0, 1) != '!' && wildcard(group, p))
			return true;

	return perm == 'read' ? permits(l, 'write', group) : false;
}

/**
 * What rpcd would have granted from the gated groups of `acl` (orbo.json) to an account with its
 * own lists `l`: { scope: [[object, function], …] }, for `session grant`.
 */
function grants(acl, l) {
	const out = {};

	for (let group in GATED) {
		for (let perm in ['read', 'write']) {
			const scopes = acl?.[group]?.[perm];

			if (!scopes || !permits(l, perm, group))
				continue;

			for (let scope, objects in scopes) {
				out[scope] ??= [];

				if (type(objects) == 'array')
					for (let o in objects)
						push(out[scope], [o, perm]);
				else
					for (let o, fns in objects)
						for (let f in fns)
							push(out[scope], [o, f]);
			}

			push(out['access-group'] ??= [], [group, perm]);
		}
	}

	return out;
}

/** One login section as the API shows it (never the password itself). */
function account(s) {
	const twostep = is_gated(s.read), read = ungate(s.read, twostep), write = ungate(s.write, twostep);

	return {
		username: s.username,
		role: role_of(read, write),
		root: s.username == 'root',
		password: password_kind(s.password),
		read,
		write,
		twostep,
	};
}

/** login sections (uci section objects) → accounts, file order, the first of a duplicate name only. */
function accounts(sections) {
	const out = [], seen = {};

	for (let s in sections) {
		if (type(s?.username) != 'string' || seen[s.username])
			continue;

		seen[s.username] = true;
		push(out, { ...account(s), section: s['.name'] });
	}

	return out;
}

/** Field error for a username, or null. */
function check_username(name) {
	if (type(name) != 'string' || name == '')
		return 'required';

	return match(name, USERNAME) ? null : 'bad-name';
}

/** Field error for a password, or null (same rules as the root password, orbo.admin). */
function check_password(pw) {
	if (type(pw) != 'string' || !length(pw))
		return 'required';

	if (index(pw, '\n') >= 0 || index(pw, '\r') >= 0 || index(pw, '\x00') >= 0)
		return 'bad-value';

	if (length(pw) > PASSWORD_MAX)
		return 'too-long';

	let chars = 0;

	for (let i = 0; i < length(pw); i++)
		if ((ord(pw, i) & 0xc0) != 0x80)
			chars++;

	return chars < PASSWORD_MIN ? 'too-short' : null;
}

/** Admins left if `username` got `role` (null = removed). */
function admins_after(list, username, role) {
	let n = 0;

	for (let a in list) {
		const r = a.username == username ? role : a.role;

		if (r == 'admin' && a.password != 'none')
			n++;
	}

	return n;
}

/** A free UCI section name for a username ([A-Za-z0-9_] only). */
function section_name(username, taken) {
	const base = 'login_' + replace(username, /[^A-Za-z0-9_]/g, '_');
	let name = base;

	for (let i = 2; taken[name]; i++)
		name = `${base}_${i}`;

	return name;
}

export {
	ROLES, FAMILY, ROUNDS, sha256, sha256_soft, sha256_crypt, salt_from, hash_password, role_of, lists_for, password_kind, accounts,
	check_username, check_password, admins_after, section_name,
	GATED, TWOSTEP, is_gated, ungate, gate, gate_conflict, permits, grants
};
