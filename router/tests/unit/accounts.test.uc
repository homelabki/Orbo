// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// accounts (#257): SHA-256 crypt (checked against OpenSSL / glibc vectors), roles from rpcd ACL
// lists, and the orbo.accounts plugin on a fake /etc/config/rpcd: root never written, the last
// admin kept, LuCI-made accounts shown as they are.

'use strict';

import { test, eq, ok, done } from 't';
import * as A from 'orbo.accounts';

for (let k, v in { UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_UNKNOWN_ERROR: 9 })
	global[k] = v;

test('sha256: the ucode fallback and the native digest agree', () => {
	for (let m in ['', 'abc', 'a\x00b\xff', A.sha256('x') + 'tail', sprintf('%200s', 'long')])
		eq(hexenc(A.sha256(m)), hexenc(A.sha256_soft(m)));
});

test('sha256 and sha256-crypt match the reference vectors', () => {
	eq(hexenc(A.sha256('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
	eq(hexenc(A.sha256('')), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
	eq(hexenc(A.sha256('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq')),
		'248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1');
	// Drepper's specification, and `openssl passwd -5` for the rounds= form.
	eq(A.sha256_crypt('Hello world!', 'saltstring'), '$5$saltstring$5B8vYYiY.CVt1RlTTf8KbXBH3hsxY/GNooZaBBGWEc5');
	eq(A.sha256_crypt('x', 'abc', 1000), '$5$rounds=1000$abc$UxKib5kobt2BZp/yfOEWbjik.BPMiS9MzbXyO6zXMC0');
	eq(A.sha256_crypt('copper-lantern-river-42', 'abcdefghijklmnop', 1000),
		'$5$rounds=1000$abcdefghijklmnop$qS5y937Mjp80Xeo.HGKHw1D4uU0nBrU.sps9c/QKMX1');
});

test('hash_password: 16 salt characters from 12 random bytes, 1000 rounds', () => {
	const h = A.hash_password('copper-lantern-river-42', '\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b');
	ok(match(h, /^\$5\$rounds=1000\$[.\/0-9A-Za-z]{16}\$[.\/0-9A-Za-z]{43}$/), h);
	eq(A.salt_from('\xff\xff\xff'), 'zzzz');
});

test('roles from read/write lists', () => {
	eq(A.role_of(['*'], ['*']), 'admin');
	eq(A.role_of('*', '*'), 'admin');
	eq(A.role_of(['*'], null), 'readonly');
	eq(A.role_of(['*'], []), 'readonly');
	eq(A.role_of(['*', '!luci-mod-system'], ['*']), 'custom');
	eq(A.role_of(['orbo'], ['orbo']), 'custom');
	// family (#263)
	eq(A.role_of(['orbo-family'], ['orbo-family']), 'family');
	eq(A.role_of('orbo-family', 'orbo-family'), 'family');
	eq(A.role_of(['orbo-family'], null), 'custom');
	eq(A.role_of(['orbo-family', 'orbo'], ['orbo-family']), 'custom');
	eq(A.lists_for('family'), { read: ['orbo-family'], write: ['orbo-family'] });
	eq(A.role_of(A.lists_for('family').read, A.lists_for('family').write), 'family');
	eq(A.role_of(null, null), 'custom');
	eq(A.password_kind('$p$root'), 'shadow');
	eq(A.password_kind('$1$abc$def'), 'hash');
	eq(A.password_kind(''), 'none');
	eq(A.password_kind(null), 'none');
});

test('usernames and passwords', () => {
	eq(A.check_username('alice'), null);
	eq(A.check_username('kid.room-2'), null);
	eq(A.check_username(''), 'required');
	eq(A.check_username('-x'), 'bad-name');
	eq(A.check_username('a b'), 'bad-name');
	eq(A.check_username('abcdefghijklmnopqrstuvwxyz012345'), null, '32 characters');
	eq(A.check_username('abcdefghijklmnopqrstuvwxyz0123456'), 'bad-name');
	eq(A.check_password('short'), 'too-short');
	eq(A.check_password('été-hiver-a'), null, 'counts characters, not bytes');
	eq(A.check_password('with\nnewline-long'), 'bad-value');
	eq(A.section_name('kid.room', { login_kid_room: true }), 'login_kid_room_2');
});

/* ── the plugin ──────────────────────────────────────────────────────────── */

// rpcd's session object: `list` sends one message per session, `destroy` is logged.
const SESSIONS = [
	{ ubus_rpc_session: 'a1', data: { username: 'alice' } },
	{ ubus_rpc_session: 'r1', data: { username: 'root' } },
	{ ubus_rpc_session: 'a2', data: { username: 'alice' } },
];
function fake_defer(object, method, args, cb, datacb) {
	push(global.FAKE.deferred, `${object} ${method}${args?.ubus_rpc_session ? ' ' + args.ubus_rpc_session : ''}`);
	if (object == 'session' && method == 'list')
		for (let s in SESSIONS)
			datacb(s);
	cb(0, null);
	return {};
}

const ROOT = { '.type': 'login', username: 'root', password: '$p$root', read: ['*'], write: ['*'] };

function reset(extra) {
	global.FAKE = {
		defer: fake_defer,
		wall: 1795350000,
		files: { '/dev/urandom': '\x10\x20\x30\x40\x50\x60\x70\x80\x90\xa0\xb0\xc0' },
		deferred: [],
		uciconf: {
			rpcd: {
				main: { '.type': 'rpcd', socket: '/var/run/ubus/ubus.sock', timeout: '30' },
				cfg014999: { ...ROOT },
				...(extra ?? {}),
			},
		},
	};
}

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-accounts.uc')()['orbo.accounts'];

function call(method, args) {
	const replies = [];
	const req = { args: { ...(args ?? {}) }, reply: (data, code) => push(replies, { code: code ?? 0, data }) };
	const ret = api[method].call(req);
	if (type(ret) == 'object') push(replies, { code: 0, data: ret });
	return replies[0];
}

const names = (r) => map(r.data.accounts, (a) => `${a.username}:${a.role}`);

test('list: root and a LuCI-made account, no password shown', () => {
	reset({ luci_ro: { '.type': 'login', username: 'viewer', password: '$1$x$y', read: ['*'] } });
	const r = call('list');
	eq(r.data.accounts[0], { username: 'root', role: 'admin', root: true, password: 'shadow', read: ['*'], write: ['*'], twostep: false });
	eq(r.data.accounts[1], { username: 'viewer', role: 'readonly', root: false, password: 'hash', read: ['*'], write: [], twostep: false });
});

test('add: hash, lists, named section; rules', () => {
	reset();
	eq(call('add', { username: 'alice', password: 'short', role: 'boss' }).data.error.fields,
		{ password: 'too-short', role: 'bad-value' });
	eq(call('add', { username: 'root', password: 'copper-lantern-river-42', role: 'admin' }).data.error.fields,
		{ username: 'exists' });
	const r = call('add', { username: 'alice', password: 'copper-lantern-river-42', role: 'readonly' });
	eq(names(r), ['root:admin', 'alice:readonly']);
	const s = global.FAKE.uciconf.rpcd.login_alice;
	eq([s['.type'], s.username, s.read, s.write], ['login', 'alice', ['*'], null]);
	ok(match(s.password, /^\$5\$rounds=1000\$/), s.password);
	eq(global.FAKE.commits, ['rpcd']);
	eq(global.FAKE.uciconf.rpcd.cfg014999, ROOT, 'root untouched');
	call('add', { username: 'bob', password: 'copper-lantern-river-42', role: 'admin' });
	eq(global.FAKE.uciconf.rpcd.login_bob.write, ['*']);
});

test('update: role and password; root refused; last admin kept', () => {
	reset({ x: { '.type': 'login', username: 'alice', password: '$p$alice', read: ['*'], write: ['*'] } });
	eq(call('update', { username: 'root', role: 'readonly' }).data.error.fields, { username: 'not-allowed' });
	eq(call('update', { username: 'root', password: 'copper-lantern-river-42' }).data.error.fields, { username: 'not-allowed' });
	eq(call('update', { username: 'nobody', role: 'readonly' }).data.error.fields, { username: 'not-found' });
	eq(call('update', { username: 'alice' }).data.error.fields, { role: 'required' });
	eq(names(call('update', { username: 'alice', role: 'readonly' })), ['root:admin', 'alice:readonly']);
	eq(global.FAKE.uciconf.rpcd.x.write, null);
	eq(global.FAKE.deferred, ['session list', 'session destroy a1', 'session destroy a2'], 'her sessions end');
	global.FAKE.deferred = [];
	const r = call('update', { username: 'alice', password: 'copper-lantern-river-42' });
	eq(global.FAKE.deferred, [], 'a new password alone keeps the sessions');
	eq(r.data.accounts[1].password, 'hash', '$p$ replaced by a hash');
	eq(global.FAKE.uciconf.rpcd.cfg014999, ROOT, 'root untouched');

	// No admin root (edited by hand): the only admin cannot be demoted or removed.
	reset({ x: { '.type': 'login', username: 'alice', password: '$p$alice', read: ['*'], write: ['*'] } });
	global.FAKE.uciconf.rpcd.cfg014999.write = null;
	eq(call('update', { username: 'alice', role: 'readonly' }).data.error.fields, { role: 'last-admin' });
	eq(call('remove', { username: 'alice' }).data.error.fields, { username: 'last-admin' });
});

test('family (#263): add and change roles to and from family', () => {
	reset();
	eq(names(call('add', { username: 'kids', password: 'copper-lantern-river-42', role: 'family' })), ['root:admin', 'kids:family']);
	eq([global.FAKE.uciconf.rpcd.login_kids.read, global.FAKE.uciconf.rpcd.login_kids.write], [['orbo-family'], ['orbo-family']]);
	eq(names(call('update', { username: 'kids', role: 'readonly' })), ['root:admin', 'kids:readonly']);
	eq([global.FAKE.uciconf.rpcd.login_kids.read, global.FAKE.uciconf.rpcd.login_kids.write], [['*'], null]);
	eq(names(call('update', { username: 'kids', role: 'family' })), ['root:admin', 'kids:family']);
	eq(global.FAKE.uciconf.rpcd.login_kids.write, ['orbo-family']);
});

test('remove: an account, never root', () => {
	reset({ x: { '.type': 'login', username: 'alice', password: '$1$a$b', read: ['*'] } });
	eq(call('remove', { username: 'root' }).data.error.fields, { username: 'not-allowed' });
	eq(names(call('remove', { username: 'alice' })), ['root:admin']);
	eq(global.FAKE.deferred, ['session list', 'session destroy a1', 'session destroy a2']);
	eq(global.FAKE.uciconf.rpcd.x, null);
	eq(global.FAKE.uciconf.rpcd.cfg014999, ROOT);
});

done();
