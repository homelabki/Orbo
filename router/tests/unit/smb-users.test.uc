// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// SMB users (#170): /usr/libexec/orbo-smb-users writes the `ksmbd` UCI users to ksmbd's password
// file, keeps the lines it did not write, removes the users deleted in UCI and reloads ksmbd only
// when the file changed.

'use strict';

import { test, eq, ok, done } from 't';

const H = 'iEb36u6PsRetBr3YMLdYbA==', H2 = 'MEHvgQVl6NGw+3nJ4C9VSA==';

global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };
global.ORBO_SMB_USERS_TEST = true;

function router(ksmbd) {
	return { wall: 1795350000, files: {}, exec: { '/etc/init.d/ksmbd': true }, system: [], uciconf: { ksmbd } };
}

const here = sourcepath(0, true);
global.FAKE = router({});
const syncer = loadfile(here + '/../../libexec/orbo-smb-users')();

const user = (name, hash) => ({ '.type': 'orbo_user', '.name': `u_${name}`, name, password_hash: hash });

test('writes the users, mode 0600, and reloads ksmbd', () => {
	global.FAKE = router({ g: { '.type': 'globals', '.name': 'g' }, a: user('anna', H), b: user('bob', H2) });
	global.FAKE.files['/etc/ksmbd/ksmbdpwd.db'] = `admin:${H2}\n`;
	eq(syncer.sync(), 0);
	eq(global.FAKE.files['/etc/ksmbd/ksmbdpwd.db'], `admin:${H2}\nanna:${H}\nbob:${H2}\n`);
	eq(global.FAKE.perms['/etc/ksmbd/ksmbdpwd.db.orbo-tmp'], 0600);
	eq(global.FAKE.files['/etc/ksmbd/orbo-users'], 'anna\nbob\n');
	eq(global.FAKE.system, ['/etc/init.d/ksmbd reload >/dev/null 2>&1']);

	global.FAKE.system = [];
	eq(syncer.sync(), 0);
	eq(global.FAKE.system, [], 'no reload when nothing changed');
});

test('a user removed in UCI (rollback, Remove) leaves the file; hand-made users stay', () => {
	global.FAKE = router({ b: user('bob', H) });
	global.FAKE.files['/etc/ksmbd/ksmbdpwd.db'] = `admin:${H2}\nanna:${H}\nbob:${H2}\n`;
	global.FAKE.files['/etc/ksmbd/orbo-users'] = 'anna\nbob\n';
	eq(syncer.sync(), 0);
	eq(global.FAKE.files['/etc/ksmbd/ksmbdpwd.db'], `admin:${H2}\nbob:${H}\n`);
	eq(global.FAKE.files['/etc/ksmbd/orbo-users'], 'bob\n');

	global.FAKE.uciconf.ksmbd = {};
	eq(syncer.sync(), 0);
	eq(global.FAKE.files['/etc/ksmbd/ksmbdpwd.db'], `admin:${H2}\n`);
	eq(global.FAKE.files['/etc/ksmbd/orbo-users'], '');
});

test('nothing to do: no users and none written before, or no ksmbd', () => {
	global.FAKE = router({});
	eq(syncer.sync(), 0);
	eq(global.FAKE.files, {});

	global.FAKE = router({ a: user('anna', H) });
	delete global.FAKE.exec['/etc/init.d/ksmbd'];
	eq(syncer.sync(), 0);
	eq(global.FAKE.files, {});
	ok(!length(global.FAKE.system));
});

done();
