// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.backup (#255): the rpcd plugin (router/ucode/orbo-backup.uc) against a fake file system, uci,
// the backup program (/usr/libexec/orbo-backup) and orbo.wizard: status from both histories (flash
// and a USB drive), settings with secrets kept out of UCI and the crontab line, "Back up now" with
// the remote copy started detached, download, compare against the current configuration, restore
// handed to orbo.wizard restore. Also the safe-apply hook's label (router/lib/orbo/safeapply.uc).

'use strict';

import { test, eq, ok, done } from 't';
import * as B from 'orbo.backup';
import * as L from 'orbo.safeapply';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9,
	UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const T0 = 1795350000;
const ARCHIVE = '\x1f\x8bARCHIVE';
const MD5 = (c) => sprintf('%032d', c);
const NET_OLD = { lan: { '.type': 'interface', '.name': 'lan', '.anonymous': false, '.index': 0, ipaddr: '192.168.1.1' } };
const NET_NOW = { lan: { '.type': 'interface', '.name': 'lan', '.anonymous': false, '.index': 0, ipaddr: '192.168.8.1' } };

function entry(id, t, reason, files, extra) {
	return { id, time: t, reason, size: 9, full: reason != 'apply', files, ...(extra ?? {}) };
}

global.FAKE = {
	wall: T0,
	append: true,
	files: {
		'/proc/mounts': '/dev/root /rom squashfs ro 0 0\n/dev/sda1 /mnt/sda1 vfat rw,relatime 0 0\n',
		'/etc/crontabs/root': '* * * * * /usr/libexec/orbo-traffic sample\n',
		'/etc/orbo-backups/index.json': sprintf('%J', { version: 1, entries: [
			entry('20261201-033000', T0 - 3 * 86400, 'scheduled', { network: MD5(1), system: MD5(2) }),
			entry('20261202-101500', T0 - 2 * 86400, 'apply', { network: MD5(3), system: MD5(2) }, { label: 'Wi-Fi' }),
		] }),
		'/etc/orbo-backups/20261202-101500.tar.gz': ARCHIVE,
		'/mnt/sda1/orbo-backups/index.json': sprintf('%J', { version: 1, entries: [
			entry('20261203-033000', T0 - 86400, 'scheduled', { network: MD5(3), system: MD5(2) }),
		] }),
		'/etc/orbo-backups/state.json': sprintf('%J', { last: { time: T0 - 86400, reason: 'scheduled', ok: true } }),
		'/usr/libexec/orbo-backup': '#!/usr/bin/ucode',
	},
	dirs: null,
	uciconf: {
		orbo: { main: { '.type': 'orbo' } },
		system: { cfg01: { '.type': 'system', hostname: 'orbo home' } },
	},
	cli: {},
	system: [],
	deferred: [],
};
global.FAKE.popen = (cmd) => {
	const F = global.FAKE;
	let m = match(cmd, /^\/usr\/libexec\/orbo-backup (.*) 2>\/dev\/null$/);

	if (m) {
		push(F.cli_calls ??= [], m[1]);
		return { out: sprintf('%J\n', F.cli[m[1]] ?? {}), rc: 0 };
	}

	if (index(cmd, 'df -kP ') == 0)
		return { out: 'Filesystem 1024-blocks Used Available Capacity Mounted on\noverlayfs:/overlay 20480 512 19968 3% /\n', rc: 0 };

	if (index(cmd, 'md5sum /etc/config/*') == 0)
		return { out: `${MD5(4)}  /etc/config/network\n${MD5(2)}  /etc/config/system\n`, rc: 0 };

	if (index(cmd, 'tar -tzf ') == 0)
		return { out: 'etc/config/network\netc/config/system\n', rc: 0 };

	if (index(cmd, 'tar -xzOf ') == 0)
		return { out: 'OLD', rc: 0 };

	return null;
};
global.FAKE.uci_dir = (dir) => {
	const F = global.FAKE;
	const text = F.files[`${dir}/network`];

	return { network: text == 'OLD' ? NET_OLD : (text == 'NOW' ? NET_NOW : null) };
};
global.FAKE.files['/etc/config/network'] = 'NOW';
global.FAKE.defer = (object, method, args, cb) => {
	push(global.FAKE.deferred, { object, method, args });
	cb(global.FAKE.defer_rc ?? 0, global.FAKE.defer_reply);
	return {};
};
global.time = () => global.FAKE.wall;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-backup.uc')()['orbo.backup'];

function call(method, args) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => push(replies, { code: code ?? 0, data }),
		defer: () => ({}),
	};

	api[method].call(req);

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

const SETTINGS = {
	schedule: 'daily', day: 'sun', time: '02:15', before_apply: true, usb: true, local_max: 128,
	remote: { type: 'webdav', url: 'https://nas.lan/dav/router', user: 'me', password: 'pw', encrypt: true, passphrase: 'long passphrase' },
};

test('status: both histories, newest first, no secrets', () => {
	const r = call('status');
	const s = r.data;

	eq(r.code, 0);
	eq(map(s.backups, (b) => [b.id, b.where]), [
		['20261203-033000', 'usb'], ['20261202-101500', 'flash'], ['20261201-033000', 'flash'],
	]);
	eq(s.backups[1].label, 'Wi-Fi');
	eq(s.where, 'usb', 'a USB drive is mounted and the option is on by default');
	eq(s.usb.mount, '/mnt/sda1');
	eq(s.flash, { used: 18, max: 256 * 1024, free: 19968 * 1024 });
	eq(s.settings.remote, { type: 'none', url: '', user: '', keep: 10, encrypt: false, password_set: false, passphrase_set: false });
	eq(s.tools, { ccrypt: false, cifs: false, sftp: false });
	eq(s.last.reason, 'scheduled');
	ok(s.next > T0, 'next scheduled copy');
});

test('configure: UCI, secrets file, crontab, prune', () => {
	const bad = call('configure', { ...SETTINGS, time: '2:15', remote: { type: 'webdav', url: 'ftp://x', encrypt: false } });

	eq(bad.code, 2);
	eq(bad.data.error.fields, { time: 'bad-value', 'remote.url': 'bad-value' });

	global.FAKE.cli_calls = [];

	const r = call('configure', SETTINGS);

	eq(r.code, 0);
	eq(global.FAKE.uciconf.orbo.backup.remote_url, 'https://nas.lan/dav/router');
	eq(global.FAKE.uciconf.orbo.backup.local_max, '128');
	ok(global.FAKE.uciconf.orbo.backup.password == null, 'no password in UCI');
	eq(json(global.FAKE.files[B.SECRETS]), { password: 'pw', passphrase: 'long passphrase' });
	eq(global.FAKE.perms[B.SECRETS + '.tmp'], 0600);
	eq(global.FAKE.files['/etc/crontabs/root'],
		`* * * * * /usr/libexec/orbo-traffic sample\n15 2 * * * ${B.CLI} take scheduled ${B.CRON_TAG}\n`);
	eq(global.FAKE.cli_calls, ['prune']);
	eq([r.data.settings.remote.password_set, r.data.settings.remote.passphrase_set], [true, true]);
	eq(r.data.where, 'usb');

	// Saving again without the secrets keeps them.
	call('configure', { ...SETTINGS, remote: { ...SETTINGS.remote, password: '', passphrase: '' } });
	eq(json(global.FAKE.files[B.SECRETS]), { password: 'pw', passphrase: 'long passphrase' });
});

test('take: the program writes the copy, the remote copy is detached', () => {
	global.FAKE.cli['take manual'] = { entry: { id: '20261204-120000', time: T0, reason: 'manual', size: 9, full: true, where: 'usb', configs: 2 } };
	global.FAKE.system = [];

	const r = call('take');

	eq(r.code, 0);
	eq(r.data.entry.id, '20261204-120000');
	eq(global.FAKE.system, [`(${B.CLI} push 20261204-120000) </dev/null >/dev/null 2>&1 &`]);

	global.FAKE.cli['take manual'] = { skipped: 'unchanged', id: '20261203-033000' };
	global.FAKE.system = [];
	eq(call('take').data.skipped, 'unchanged');
	eq(length(global.FAKE.system), 1, 'the newest copy still goes to the remote');

	global.FAKE.cli['take manual'] = { error: { kind: 'no-space', message: 'not enough free flash for a backup' } };
	eq(call('take').data.error.fields, { space: 'no-space' });
});

test('remove', () => {
	eq(call('remove', { id: '../x' }).data.error.fields, { id: 'required' });
	global.FAKE.cli['remove 20261201-033000'] = { removed: '20261201-033000' };
	eq(call('remove', { id: '20261201-033000' }).code, 0);
	global.FAKE.cli['remove 20261101-033000'] = { error: { kind: 'not-found', message: 'no backup' } };
	eq(call('remove', { id: '20261101-033000' }).data.error.fields, { id: 'not-found' });
});

test('download', () => {
	const r = call('download', { id: '20261202-101500' });

	eq(r.data, { name: 'backup-orbo-home-20261202-101500.tar.gz', size: length(ARCHIVE), data: b64enc(ARCHIVE) });
	eq(call('download', { id: '20261201-033000' }).data.error.fields, { id: 'not-found' }, 'file missing');
	eq(call('download', { id: 'nope' }).code, 4);
});

test('compare with the current configuration', () => {
	const r = call('compare', { id: '20261202-101500' });

	eq(r.code, 0);
	eq(r.data.against, 'current');
	eq(r.data.configs, [{ config: 'network', change: 'changed', changes: [
		{ section: 'lan', type: 'interface', option: 'ipaddr', change: 'changed', before: '192.168.1.1', after: '192.168.8.1' },
	] }], 'only the config whose checksum differs');
	eq(call('compare', { id: '20261202-101500', against: '20261101-000000' }).data.error.fields, { against: 'not-found' });
});

test('restore goes to orbo.wizard restore in the caller session', () => {
	global.FAKE.defer_reply = { configs: ['network'], skipped: [], status: { state: 'staged' } };

	const r = call('restore', { id: '20261202-101500', ubus_rpc_session: 'sid1' });

	eq(r.data.configs, ['network']);
	eq(global.FAKE.deferred[-1], { object: 'orbo.wizard', method: 'restore', args: { archive: b64enc(ARCHIVE), ubus_rpc_session: 'sid1' } });

	global.FAKE.defer_rc = 9;
	global.FAKE.defer_reply = { error: { kind: 'conflict', message: 'a change set is waiting for confirmation' } };
	eq(call('restore', { id: '20261202-101500', ubus_rpc_session: 'sid1' }).data.error.kind, 'conflict');
	eq(call('restore', { id: '20261202-101500' }).data.error.fields, { ubus_rpc_session: 'required' });
});

test('safe-apply hook label', () => {
	const s = { labels: { sid1: { a: 'Wi-Fi', b: 'DNS', c: 'Wi-Fi' }, sid2: { x: 'Other' } } };

	eq(L.backup_label(s, 'sid1'), 'Wi-Fi, DNS');
	eq(L.backup_label(s, 'none'), '');
	eq(L.backup_label(null, 'sid1'), '');
});

done();
