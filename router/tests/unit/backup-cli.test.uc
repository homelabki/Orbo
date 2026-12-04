// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// backups (#255): the program that writes the history (router/libexec/orbo-backup), run against a
// fake file system, uci and commands: a copy before an apply (tar of /etc/config, skipped when
// unchanged), a full copy (sysupgrade -b), the size cap, remove, the WebDAV remote copy (201 Created
// is success, older copies deleted beyond `keep`), encryption refused without ccrypt.

'use strict';

import { test, eq, ok, done } from 't';

const FLASH = '/etc/orbo-backups';
let md5 = '0123456789abcdef0123456789abcdef';

global.FAKE = {
	wall: 1795350000,
	append: false,
	files: { '/proc/mounts': '/dev/root /rom squashfs ro 0 0\n' },
	dirs: null,
	uciconf: { orbo: { backup: { '.type': 'backup' } }, system: { s: { '.type': 'system', hostname: 'orbo' } } },
	fetch: { out: 'HTTP error 201\n', rc: 8 },
};
global.FAKE.popen = (cmd) => {
	const F = global.FAKE;

	push(F.log, cmd);

	if (index(cmd, 'md5sum /etc/config/*') == 0)
		return { out: `${md5}  /etc/config/network\n`, rc: 0 };

	let m = match(cmd, /^tar -czf '([^']+)'/) ?? match(cmd, /^\/sbin\/sysupgrade -k -b '([^']+)'/);

	if (m) {
		F.files[m[1]] = index(cmd, 'sysupgrade') >= 0 ? '\x1f\x8bFULL-ARCHIVE-xxxxxxxxxxxxxxxxxxxx' : '\x1f\x8bCONFIG';
		return { out: '', rc: 0 };
	}

	if (index(cmd, 'df -kP') == 0)
		return { out: 'Filesystem 1024-blocks Used Available Capacity Mounted on\noverlay 20480 512 19968 3% /\n', rc: 0 };

	if (index(cmd, '/bin/uclient-fetch') == 0)
		return F.fetch;

	return { out: '', rc: 0 };
};

const here = sourcepath(0, true);
const real_exit = exit, real_print = print;
const cli = loadfile(here + '/../../libexec/orbo-backup');

function run(...args) {
	let out = null;

	global.FAKE.log = [];
	global.ARGV = args;
	global.print = (s) => { out = json(s); };
	global.exit = (code) => die('exit');

	try {
		cli();
	}
	catch (e) {
		// exit() at the end of the program
	}

	global.exit = real_exit;
	global.print = real_print;

	return out;
}

const index_of = (dir) => json(global.FAKE.files[`${dir ?? FLASH}/index.json`] ?? '{"entries":[]}').entries;

test('a copy before an apply, skipped when unchanged', () => {
	const r = run('take', 'apply', 'Wi-Fi');

	eq([r.entry?.reason, r.entry?.label, r.entry?.full, r.entry?.where], ['apply', 'Wi-Fi', false, 'flash']);
	ok(global.FAKE.files[`${FLASH}/${r.entry.id}.tar.gz`] == '\x1f\x8bCONFIG', 'archive on flash');
	ok(index(global.FAKE.log[1], ' -C / etc/config') > 0, 'tar of /etc/config');
	eq(run('take', 'apply').skipped, 'unchanged');
	eq(global.FAKE.files[`${FLASH}/state.json`], null, 'apply copies write no state');
});

test('a full copy after a config-only one with the same content', () => {
	const r = run('take', 'manual');

	eq([r.entry?.reason, r.entry?.full], ['manual', true]);
	eq(json(global.FAKE.files[`${FLASH}/state.json`]).last.reason, 'manual');
	eq(run('take', 'manual').skipped, 'unchanged');
});

test('off settings skip', () => {
	global.FAKE.uciconf.orbo.backup.before_apply = '0';
	eq(run('take', 'apply'), { skipped: 'off' });
	global.FAKE.uciconf.orbo.backup.before_apply = '1';
	global.FAKE.uciconf.orbo.backup.schedule = 'off';
	eq(run('take', 'scheduled'), { skipped: 'off' });
	delete global.FAKE.uciconf.orbo.backup.schedule;
});

test('size cap and remove', () => {
	global.FAKE.uciconf.orbo.backup.local_max = '64';

	for (let i = 0; i < 3; i++) {
		md5 = sprintf('%032d', i + 1);
		global.FAKE.wall++;
		run('take', 'apply');
	}

	const before = length(index_of());

	eq(run('prune').dropped, 0, 'small copies fit');
	ok(before >= 4, before);

	const id = index_of()[0].id;

	eq(run('remove', id), { removed: id });
	ok(global.FAKE.files[`${FLASH}/${id}.tar.gz`] == null, 'file gone');
	eq(run('remove', id).error.kind, 'not-found');
	eq(run('remove', '../x').error.kind, 'invalid');
});

test('WebDAV copy: 201 is success, rotation deletes older copies', () => {
	const b = global.FAKE.uciconf.orbo.backup;

	b.remote = 'webdav';
	b.remote_url = 'http://nas/dav';
	b.remote_user = 'me';
	b.remote_keep = '1';
	global.FAKE.files['/etc/orbo/backup.json'] = '{"password":"pw"}';

	const id = index_of()[-1].id;
	let r = run('push', id);

	ok(match(r.pushed, /^backup-orbo-[0-9-]+\.tar\.gz$/), r);

	const put = global.FAKE.log[0];

	ok(index(put, '--method=PUT') > 0 && index(put, `--body-file='${FLASH}/${id}.tar.gz'`) > 0 && index(put, `'http://nas/dav/${r.pushed}'`) > 0, put);
	ok(index(put, `Authorization: Basic ${b64enc('me:pw')}`) > 0, 'basic auth');

	let st = json(global.FAKE.files[`${FLASH}/state.json`]);

	eq([st.remote.ok, st.remote.running, st.pushed], [true, null, [r.pushed]]);

	// Another copy one minute later: the first one is deleted (keep 1).
	const first = r.pushed;
	const e = index_of();

	e[-1].time += 60;
	global.FAKE.files[`${FLASH}/index.json`] = sprintf('%J', { version: 1, entries: e });
	r = run('push', id);
	ok(r.pushed != first, r);
	ok(length(filter(global.FAKE.log, (c) => index(c, '--method=DELETE') > 0 && index(c, first) > 0)) == 1, global.FAKE.log);

	global.FAKE.fetch = { out: 'HTTP error 401\n', rc: 8 };
	r = run('push', id);
	eq(r.error.message, 'HTTP 401');
	st = json(global.FAKE.files[`${FLASH}/state.json`]);
	eq([st.remote.ok, st.remote.error], [false, 'HTTP 401']);
});

test('encryption needs ccrypt, recorded as a failed copy', () => {
	global.FAKE.uciconf.orbo.backup.encrypt = '1';

	const r = run('push', index_of()[-1].id);

	eq(r.error.kind, 'not-found');
	eq(json(global.FAKE.files[`${FLASH}/state.json`]).remote.ok, false);
});

test('usage', () => {
	eq(run('nope').error.kind, 'invalid');
});

done();
