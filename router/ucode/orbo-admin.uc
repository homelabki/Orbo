// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.admin` (Settings, #64, docs/api.md): the root password and
// SSH password sign-in, the two admin settings that are not network-affecting UCI and so do not go
// through safe apply (the setup wizard's `finish` writes them the same way).

'use strict';

import { readfile, popen } from 'fs';
import { cursor } from 'uci';

const ROOT = getenv('ORBO_ROOT') ?? '';
const SHADOW = `${ROOT}/etc/shadow`;
const AUTHORIZED_KEYS = `${ROOT}/etc/dropbear/authorized_keys`;
const PASSWORD_MIN = 10;
const PASSWORD_MAX = 256;

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, kind == 'invalid' ? UBUS_STATUS_INVALID_ARGUMENT : UBUS_STATUS_UNKNOWN_ERROR);
	return null;
}

function guard(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.admin: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

/** root's shadow entry: [has a password, last change (Unix seconds) or null]. */
function root_shadow() {
	for (let line in split(readfile(SHADOW) ?? '', '\n')) {
		const f = split(line, ':');

		if (f[0] == 'root') {
			const set = length(f[1] ?? '') > 0 && !(substr(f[1], 0, 1) in ['!', '*']);
			const days = match(f[2] ?? '', /^[0-9]+$/) ? +f[2] : null;

			return [set, days ? days * 86400 : null];
		}
	}

	return [false, null];
}

function key_count() {
	let n = 0;

	for (let l in split(readfile(AUTHORIZED_KEYS) ?? '', '\n')) {
		l = trim(l);

		if (length(l) && substr(l, 0, 1) != '#')
			n++;
	}

	return n;
}

function key_only() {
	let on = false;

	cursor().foreach('dropbear', 'dropbear', (s) => {
		if (s.PasswordAuth in ['off', '0'])
			on = true;
	});

	return on;
}

function view() {
	const sh = root_shadow();
	const out = { password_set: sh[0], ssh: { keys: key_count(), key_only: key_only() } };

	if (sh[1] != null)
		out.password_changed = sh[1];

	return out;
}

function m_status(req) {
	return view();
}

function m_set_password(req, args) {
	const pw = args.password;

	if (type(pw) != 'string' || !length(pw))
		return fail(req, 'invalid', 'password required', { password: 'required' });

	if (index(pw, '\n') >= 0 || index(pw, '\r') >= 0 || index(pw, '\x00') >= 0)
		return fail(req, 'invalid', 'password has a line break', { password: 'bad-value' });

	if (length(pw) > PASSWORD_MAX)
		return fail(req, 'invalid', 'password too long', { password: 'too-long' });

	// Characters, not bytes (UTF-8 continuation bytes are not counted).
	let chars = 0;

	for (let i = 0; i < length(pw); i++)
		if ((ord(pw, i) & 0xc0) != 0x80)
			chars++;

	if (chars < PASSWORD_MIN)
		return fail(req, 'invalid', 'password too short', { password: 'too-short' });

	const before = readfile(SHADOW);
	const p = popen('passwd root >/dev/null 2>&1', 'w');

	if (!p)
		return fail(req, 'unknown', 'cannot run passwd');

	p.write(`${pw}\n${pw}\n`);
	p.close();

	if (readfile(SHADOW) == before)
		return fail(req, 'unknown', 'passwd did not change /etc/shadow');

	return view();
}

function m_set_ssh(req, args) {
	if (type(args.key_only) != 'bool')
		return fail(req, 'invalid', 'key_only must be true or false', { key_only: 'required' });

	if (args.key_only && !key_count())
		return fail(req, 'invalid', 'add an SSH key first', { key_only: 'no-key' });

	const want = args.key_only ? 'off' : 'on';
	const c = cursor();
	let changed = false;

	c.foreach('dropbear', 'dropbear', (s) => {
		for (let o in ['PasswordAuth', 'RootPasswordAuth'])
			if (s[o] != want) {
				c.set('dropbear', s['.name'], o, want);
				changed = true;
			}
	});

	if (changed) {
		c.commit('dropbear');
		system('/etc/init.d/dropbear restart >/dev/null 2>&1');
	}

	return view();
}

return {
	'orbo.admin': {
		status: { args: {}, call: guard(m_status) },
		setPassword: { args: { password: '' }, call: guard(m_set_password) },
		setSsh: { args: { key_only: false }, call: guard(m_set_ssh) },
	},
};
