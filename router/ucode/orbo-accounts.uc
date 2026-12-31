// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.accounts` (#257, docs/api.md): sign-in accounts shared with
// LuCI. They are rpcd `login` sections in /etc/config/rpcd (see router/lib/orbo/accounts.uc), so
// rpcd itself enforces their rights on every call, in Orbo and in LuCI alike. root's section is
// never written here (two-step sign-in, #395, adds its gate to it); the last admin cannot be removed or demoted. Written directly (not network
// configuration, no safe apply); rpcd reads the file at every sign-in, so nothing is reloaded.

'use strict';

import { readfile, open, rename } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as A from 'orbo.accounts';
import * as R from 'orbo.rpc';
import { files } from 'orbo.files';
import * as T from 'orbo.twostep'; // two-step sign-in (#395)

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/**
 * Ends the account's open sessions, Orbo's and LuCI's alike: rpcd keeps the rights a session got at
 * sign-in until it times out, so a removed or demoted account would keep them for hours otherwise.
 * Asynchronous (rpcd's own `session` object, called from inside rpcd): runs after the reply.
 */
function sign_out(username) {
	const sids = [];

	try {
		bus().defer('session', 'list', {}, () => {
			for (let sid in sids)
				bus().defer('session', 'destroy', { ubus_rpc_session: sid }, () => null);
		}, (msg) => {
			// A session past its second step carries the name in T.MARK (#395).
			if ((msg?.data?.username == username || msg?.data?.[T.MARK] == username) && type(msg?.ubus_rpc_session) == 'string')
				push(sids, msg.ubus_rpc_session);
		});
	}
	catch (e) {
		conn = null;
		warn(`orbo.accounts: cannot sign ${username} out: ${e}\n`);
	}
}

const F = files({ readfile, open, rename });

/** two-step (#395): forgets the codes of an account that goes, or of an older one with a new account's name. */
function forget_twostep(username) {
	const db = T.parse(readfile(T.FILE));

	if (!db?.users?.[username])
		return;

	delete db.users[username];

	if (!F.save(T.FILE, db))
		die(`cannot write ${T.FILE}`);
}

const fail = R.fail;
const guard = R.guard('orbo.accounts');

/** { c: cursor, list: accounts with their section names, taken: section names in use }. */
function load() {
	const c = cursor(), sections = [], taken = {};

	c.foreach('rpcd', null, (s) => {
		taken[s['.name']] = true;

		if (s['.type'] == 'login')
			push(sections, s);
	});

	return { c, list: A.accounts(sections), taken };
}

function view(list) {
	return {
		accounts: map(list, (a) => ({
			username: a.username, role: a.role, root: a.root, password: a.password, read: a.read, write: a.write,
			twostep: a.twostep,
		})),
	};
}

function find(list, username) {
	for (let a in list)
		if (a.username == username)
			return a;

	return null;
}

function new_hash(pw) {
	const raw = readfile('/dev/urandom', 12);

	if (type(raw) != 'string' || length(raw) < 12)
		die('cannot read /dev/urandom');

	return A.hash_password(pw, raw);
}

function set_role(c, section, role, twostep) {
	let l = A.lists_for(role);

	if (twostep)
		l = A.gate(l.read, l.write);

	c.set('rpcd', section, 'read', l.read);

	if (l.write)
		c.set('rpcd', section, 'write', l.write);
	else
		c.delete('rpcd', section, 'write');
}

function m_list(req) {
	return view(load().list);
}

function m_add(req, args) {
	const fields = {};
	const e_user = A.check_username(args.username), e_pw = A.check_password(args.password);

	if (e_user)
		fields.username = e_user;

	if (e_pw)
		fields.password = e_pw;

	if (!(args.role in A.ROLES))
		fields.role = args.role == null ? 'required' : 'bad-value';

	if (length(fields))
		return fail(req, 'invalid', 'invalid account', fields);

	const st = load(), c = st.c, list = st.list, taken = st.taken;

	if (find(list, args.username))
		return fail(req, 'invalid', 'this name is taken', { username: 'exists' });

	forget_twostep(args.username);

	const section = A.section_name(args.username, taken);

	c.set('rpcd', section, 'login');
	c.set('rpcd', section, 'username', args.username);
	c.set('rpcd', section, 'password', new_hash(args.password));
	set_role(c, section, args.role);
	c.commit('rpcd');

	return view(load().list);
}

/** The account an update or remove targets, or null after replying with the error. */
function target(req, list, username) {
	if (type(username) != 'string' || username == '')
		return fail(req, 'invalid', 'username required', { username: 'required' });

	const a = find(list, username);

	if (!a)
		return fail(req, 'invalid', 'no such account', { username: 'not-found' });

	// root keeps its section as OpenWrt ships it; its password is orbo.admin setPassword.
	if (a.root)
		return fail(req, 'invalid', 'root cannot be changed here', { username: 'not-allowed' });

	return a;
}

function m_update(req, args) {
	const st = load(), c = st.c, list = st.list;
	const a = target(req, list, args.username);

	if (!a)
		return null;

	const fields = {};

	if (args.role != null && !(args.role in A.ROLES))
		fields.role = 'bad-value';

	if (args.password != null) {
		const e = A.check_password(args.password);

		if (e)
			fields.password = e;
	}

	if (args.role == null && args.password == null)
		fields.role = 'required';

	if (length(fields))
		return fail(req, 'invalid', 'invalid account', fields);

	if (args.role != null && args.role != a.role && a.role == 'admin' && !A.admins_after(list, a.username, args.role))
		return fail(req, 'invalid', 'the last admin stays an admin', { role: 'last-admin' });

	const demoted = args.role != null && args.role != a.role;

	if (demoted)
		set_role(c, a.section, args.role, a.twostep);

	if (args.password != null)
		c.set('rpcd', a.section, 'password', new_hash(args.password));

	c.commit('rpcd');

	// A new role takes effect at the next sign-in: end the open ones (a new password alone keeps them, like passwd).
	if (demoted)
		sign_out(a.username);

	return view(load().list);
}

function m_remove(req, args) {
	const st = load(), c = st.c, list = st.list;
	const a = target(req, list, args.username);

	if (!a)
		return null;

	if (a.role == 'admin' && !A.admins_after(list, a.username, null))
		return fail(req, 'invalid', 'the last admin cannot be removed', { username: 'last-admin' });

	c.delete('rpcd', a.section);
	c.commit('rpcd');
	forget_twostep(a.username);
	sign_out(a.username);

	return view(load().list);
}

return {
	'orbo.accounts': {
		list: { args: {}, call: guard(m_list) },
		add: { args: { username: '', password: '', role: '' }, call: guard(m_add) },
		update: { args: { username: '', password: '', role: '' }, call: guard(m_update) },
		remove: { args: { username: '' }, call: guard(m_remove) },
	},
};
