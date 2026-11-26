// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.admin (#64): root password through `passwd` (fake), the password rules, SSH key-only refused
// without a key, dropbear restarted only on a change.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in { UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_UNKNOWN_ERROR: 9 })
	global[k] = v;

global.FAKE = {
	wall: 1795350000,
	files: { '/etc/shadow': 'root:$5$abc$def:20414:0:99999:7:::\ndaemon:*:0:0:99999:7:::\n' },
	uciconf: { dropbear: { main: { '.type': 'dropbear', '.name': 'main', PasswordAuth: 'on', RootPasswordAuth: 'on' } } },
	system: [],
};
global.FAKE.popen = (cmd, input) => {
	if (index(cmd, 'passwd root') == 0) {
		global.FAKE.passwd_input = input;
		global.FAKE.files['/etc/shadow'] = 'root:$5$new$hash:20418:0:99999:7:::\n';
		return { out: '', rc: 0 };
	}
	return null;
};
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-admin.uc')()['orbo.admin'];

function call(method, args) {
	const replies = [];
	const req = { args: { ...(args ?? {}) }, reply: (data, code) => push(replies, { code: code ?? 0, data }) };
	const ret = api[method].call(req);
	if (type(ret) == 'object') push(replies, { code: 0, data: ret });
	return replies[0];
}

test('status: password set, last change, ssh', () => {
	eq(call('status').data, { password_set: true, ssh: { keys: 0, key_only: false }, password_changed: 20414 * 86400 });
});

test('setPassword: rules, then passwd with the password twice', () => {
	eq(call('setPassword', { password: 'short' }).data.error.fields, { password: 'too-short' });
	eq(call('setPassword', { password: 'with\nnewline-long' }).data.error.fields, { password: 'bad-value' });
	eq(call('setPassword', {}).data.error.fields, { password: 'required' });
	const r = call('setPassword', { password: 'copper-lantern-river-42' });
	eq([r.code, r.data.password_changed], [0, 20418 * 86400]);
	eq(global.FAKE.passwd_input, 'copper-lantern-river-42\ncopper-lantern-river-42\n');
});

test('setSsh: key-only needs a key; dropbear restarted on change only', () => {
	eq(call('setSsh', { key_only: true }).data.error.fields, { key_only: 'no-key' });
	global.FAKE.files['/etc/dropbear/authorized_keys'] = '# comment\nssh-ed25519 AAAA test\n';
	eq(call('setSsh', { key_only: true }).data.ssh, { keys: 1, key_only: true });
	eq(global.FAKE.uciconf.dropbear.main.PasswordAuth, 'off');
	eq(global.FAKE.system, ['/etc/init.d/dropbear restart >/dev/null 2>&1']);
	call('setSsh', { key_only: true });
	eq(length(global.FAKE.system), 1, 'no change, no restart');
	eq(call('setSsh', { key_only: false }).data.ssh.key_only, false);
});

done();
