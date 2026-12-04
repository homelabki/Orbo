// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Automatic backups (#255): the pure logic in router/lib/orbo/backup.uc. Settings and their
// validation, the crontab line, the history (ids, de-duplication, size cap, USB drive), remote
// copies (URLs, commands, uclient-fetch results, rotation) and comparing two configurations.

'use strict';

import { test, eq, ok, done } from 't';
import * as B from 'orbo.backup';

const T = { year: 2026, mon: 12, mday: 4, hour: 3, min: 30, sec: 5 };

function args(over) {
	return {
		schedule: 'weekly', day: 'sun', time: '03:30', before_apply: true, usb: true, local_max: 256,
		remote: { type: 'none', encrypt: false },
		...(over ?? {}),
	};
}

test('settings defaults and UCI round trip', () => {
	const s = B.settings(null);

	eq(s, {
		schedule: 'weekly', day: 'sun', time: '03:30', before_apply: true, usb: true, local_max: 256,
		remote: { type: 'none', url: '', user: '', keep: 10, encrypt: false },
	});
	eq(B.settings(B.uci_values(s)), s, 'round trip');
	eq(B.settings({ schedule: 'hourly', local_max: '5000', before_apply: '0', remote: 'ftp' }).schedule, 'weekly');
	eq(B.settings({ local_max: '5000' }).local_max, 256, 'out of range → default');
	eq(B.settings({ before_apply: '0', usb: '0' }).before_apply, false);
});

test('settings validation', () => {
	eq(B.settings_issues(args(), {}), {});
	eq(B.settings_issues(args({ schedule: 'x', day: 'y', time: '3:30', before_apply: 1, local_max: 10 }), {}),
		{ schedule: 'bad-value', day: 'bad-value', time: 'bad-value', before_apply: 'required', local_max: 'out-of-range' });
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: 'ftp://nas/x', encrypt: false } }), {}),
		{ 'remote.url': 'bad-value' });
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: '', encrypt: false } }), {}),
		{ 'remote.url': 'required' });
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: 'https://nas.lan/dav/', encrypt: true } }), {}),
		{ 'remote.passphrase': 'required' });
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: 'https://nas.lan/dav/', encrypt: true } }), { passphrase: 'saved one' }),
		{}, 'saved passphrase kept');
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: 'https://nas.lan/dav/', encrypt: true, passphrase: 'short' } }), {}),
		{ 'remote.passphrase': 'too-short' });
	eq(B.settings_issues(args({ remote: { type: 'smb', url: '//nas/backups', encrypt: false } }), {}),
		{ 'remote.user': 'required' });
	eq(B.settings_issues(args({ remote: { type: 'sftp', url: 'sftp://nas.lan/backups', encrypt: false } }), {}),
		{ 'remote.user': 'required' });
	eq(B.settings_issues(args({ remote: { type: 'sftp', url: 'sftp://me@nas.lan/backups', encrypt: false } }), {}), {});
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: "https://nas/x';reboot", encrypt: false } }), {}),
		{ 'remote.url': 'bad-value' }, 'no quotes in a URL');
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: 'https://nas/', user: 'a b', encrypt: false } }), {}),
		{ 'remote.user': 'bad-value' });
	eq(B.settings_issues(args({ remote: { type: 'webdav', url: 'https://nas/', keep: 0, encrypt: false } }), {}),
		{ 'remote.keep': 'out-of-range' });
});

test('settings and secrets from configure', () => {
	const a = args({ remote: { type: 'webdav', url: 'https://nas.lan/dav', user: 'me', password: 'pw', encrypt: true, passphrase: 'long enough' } });

	eq(B.settings_of(a).remote, { type: 'webdav', url: 'https://nas.lan/dav', user: 'me', keep: 10, encrypt: true });
	eq(B.secrets_of({}, a), { password: 'pw', passphrase: 'long enough' });
	eq(B.secrets_of({ password: 'old', passphrase: 'older one' }, args({ remote: { type: 'webdav', url: 'https://x/', encrypt: true } })),
		{ password: 'old', passphrase: 'older one' }, 'empty keeps');
	eq(B.secrets_of({ password: 'old', passphrase: 'older one' }, args({ remote: { type: 'webdav', url: 'https://x/', encrypt: false } })),
		{ password: 'old' }, 'encryption off drops the passphrase');
	eq(B.secrets_of({ password: 'old' }, args({ remote: { type: 'webdav', url: 'https://x/', encrypt: false, clear_password: true } })),
		{}, 'password cleared');
	eq(B.secrets_of({ password: 'old' }, args()), {}, 'no remote: nothing kept');
	eq(B.settings_of(args({ remote: { type: 'none', url: 'https://x/', encrypt: true } })).remote.encrypt, false);
});

test('remote URLs', () => {
	eq(B.parse_remote('webdav', 'https://nas.lan:5006/dav/router'), { base: 'https://nas.lan:5006/dav/router/' });
	eq(B.parse_remote('webdav', 'http://192.168.1.10'), { base: 'http://192.168.1.10/' });
	eq(B.parse_remote('webdav', 'http://[fd00::10]:8080/b/'), { base: 'http://[fd00::10]:8080/b/' });
	eq(B.parse_remote('webdav', 'https://nas/x?y=1'), null);
	eq(B.parse_remote('smb', '//nas/backups/router/'), { unc: '//nas/backups', dir: 'router' });
	eq(B.parse_remote('smb', 'smb://nas.lan/share'), { unc: '//nas.lan/share', dir: '' });
	eq(B.parse_remote('smb', '//nas'), null);
	eq(B.parse_remote('sftp', 'sftp://me@nas.lan:2222/srv/backups/'), { host: 'nas.lan', port: 2222, dir: 'srv/backups', user: 'me' });
	eq(B.parse_remote('sftp', 'sftp://nas'), { host: 'nas', port: 22, dir: '' });
	eq(B.parse_remote('sftp', 'sftp://nas:99999/'), null);
});

test('crontab line', () => {
	const s = B.settings({ schedule: 'weekly', day: 'mon', time: '02:05' });

	eq(B.cron_line(s), `5 2 * * 1 ${B.CLI} take scheduled ${B.CRON_TAG}`);
	eq(B.cron_line(B.settings({ schedule: 'daily', time: '23:00' })), `0 23 * * * ${B.CLI} take scheduled ${B.CRON_TAG}`);
	eq(B.cron_line(B.settings({ schedule: 'off' })), null);

	const base = '* * * * * /usr/libexec/orbo-traffic sample\n5 4 * * 0 reboot # orbo-reboot\n';
	const on = B.crontab_merge(base, 'L # orbo-backup');

	eq(on, base + 'L # orbo-backup\n');
	eq(B.crontab_merge(on, 'M # orbo-backup'), base + 'M # orbo-backup\n', 'replaced');
	eq(B.crontab_merge(on, null), base, 'removed, the reboot line stays');
	eq(B.run_schedule(B.settings({ schedule: 'daily', day: 'tue' })), { enabled: true, day: 'daily', time: '03:30' });
	eq(B.run_schedule(B.settings({ schedule: 'off' })).enabled, false);
});

test('manifest and de-duplication', () => {
	const m = B.manifest(
		'0123456789abcdef0123456789abcdef  /etc/config/network\n' +
		'fedcba9876543210fedcba9876543210  /etc/config/https-dns-proxy\nmd5sum: x: No such file\n');

	eq(m, { network: '0123456789abcdef0123456789abcdef', 'https-dns-proxy': 'fedcba9876543210fedcba9876543210' });
	ok(B.same_manifest(m, { ...m }));
	ok(!B.same_manifest(m, { network: m.network }));
	ok(B.unchanged({ files: m, full: true }, m, true), 'same, full');
	ok(B.unchanged({ files: m, full: true }, m, false), 'config-only after a full one');
	ok(!B.unchanged({ files: m, full: false }, m, true), 'a full one after a config-only one');
	ok(!B.unchanged(null, m, false), 'first');
});

test('ids', () => {
	eq(B.new_id(T, []), '20261204-033005');
	eq(B.new_id(T, ['20261204-033005']), '20261204-033005-1');
	ok(B.valid_id('20261204-033005-1'));
	ok(!B.valid_id('../../etc/shadow'));
	ok(!B.valid_id('20261204'));
});

test('index and size cap', () => {
	const e = (id, size, t) => ({ id, time: t, size, reason: 'apply', files: {} });
	const list = [e('20261201-000000', 100, 1), e('20261202-000000', 100, 2), e('20261203-000000', 100, 3)];

	eq(B.entries_of({ entries: [...list, { id: '../x', time: 1, size: 1, reason: 'apply' }, 'junk'] }), list, 'malformed dropped');
	eq(B.entries_of(null), []);

	let r = B.prune(list, 250, 10);

	eq(map(r[0], (x) => x.id), ['20261202-000000', '20261203-000000']);
	eq(map(r[1], (x) => x.id), ['20261201-000000']);
	r = B.prune(list, 50, 10);
	eq(map(r[0], (x) => x.id), ['20261203-000000'], 'the newest always stays');
	r = B.prune(list, 1000, 1);
	eq(length(r[0]), 1);
	eq(B.caps(B.settings({ local_max: '128' }), 'flash'), { bytes: 131072, entries: B.FLASH_ENTRIES });
	eq(B.caps(B.settings(null), 'usb'), { bytes: B.USB_MAX, entries: B.USB_ENTRIES });
});

test('USB drive and free space', () => {
	const mounts = '/dev/root /rom squashfs ro 0 0\n/dev/mmcblk0p3 /overlay ext4 rw 0 0\n' +
		'/dev/sda1 /mnt/my\\040stick vfat rw,relatime 0 0\n';

	eq(B.usb_mount(mounts), '/mnt/my stick');
	eq(B.usb_mount('/dev/sda1 /mnt/sda1 vfat ro,relatime 0 0\n'), null, 'read-only');
	eq(B.usb_mount('/dev/sda1 /srv vfat rw 0 0\n'), null, 'not under /mnt');
	eq(B.usb_mount(null), null);
	eq(B.df_free('Filesystem 1024-blocks Used Available Capacity Mounted on\noverlayfs:/overlay 20480 512 19968 3% /\n'), 19968 * 1024);
	eq(B.df_free(''), null);
});

test('list for the UI', () => {
	const v = B.list_view(
		[{ id: '20261201-000000', time: 10, size: 5, reason: 'apply', label: 'Wi-Fi', files: { a: 'x', b: 'y' } }],
		[{ id: '20261202-000000', time: 20, size: 7, reason: 'scheduled', full: true, files: {} }]);

	eq(v, [
		{ id: '20261202-000000', time: 20, reason: 'scheduled', size: 7, full: true, where: 'usb', configs: 0 },
		{ id: '20261201-000000', time: 10, reason: 'apply', size: 5, full: false, where: 'flash', configs: 2, label: 'Wi-Fi' },
	]);
	eq(B.label_of(' Wi-Fi,\nDNS '), 'Wi-Fi, DNS');
	eq(B.label_of(''), null);
});

test('remote commands', () => {
	eq(B.remote_name('orbo home', T, false), 'backup-orbo-home-2026-12-04-0330.tar.gz');
	eq(B.remote_name(null, T, true), 'backup-openwrt-2026-12-04-0330.tar.gz.cpt');
	ok(B.own_remote_name('backup-orbo-2026-12-04-0330.tar.gz.cpt'));
	ok(!B.own_remote_name('photos.zip'));
	eq(B.webdav_cmd('PUT', 'https://nas/dav/b.tar.gz', '/tmp/f', 'me', "p'w"),
		`/bin/uclient-fetch -O /dev/null -T 30 --method=PUT --body-file='/tmp/f' --header='Authorization: Basic ${b64enc("me:p'w")}' 'https://nas/dav/b.tar.gz' 2>&1`);
	eq(B.webdav_cmd('DELETE', 'https://nas/dav/b', null, '', null),
		`/bin/uclient-fetch -O /dev/null -T 30 --method=DELETE 'https://nas/dav/b' 2>&1`);
	eq(B.fetch_result('', 0), { ok: true });
	eq(B.fetch_result('HTTP error 201\n', 8), { ok: true }, '201 Created');
	eq(B.fetch_result('HTTP error 401\n', 8), { ok: false, error: 'HTTP 401', status: 401 });
	eq(B.fetch_result('Connection error: Connection refused\n', 4), { ok: false, error: 'Connection error: Connection refused' });
	eq(B.fetch_result('', 5), { ok: false, error: 'exit code 5' });
	eq(B.cifs_credentials('me', 'pw'), 'username=me\npassword=pw\n');
	eq(B.sftp_batch('srv/b', '/tmp/f', 'n.tar.gz', ['old.tar.gz']), '-mkdir "srv/b"\nput "/tmp/f" "srv/b/n.tar.gz"\n-rm "srv/b/old.tar.gz"\n');
	eq(B.sftp_batch('', '/tmp/f', 'n', []), 'put "/tmp/f" "n"\n');
	ok(index(B.sftp_cmd({ host: 'nas', port: 2222 }, 'me', '/tmp/b'), "-P 2222") > 0);

	const r = B.remote_rotate(['backup-a-2026-12-01-0000.tar.gz', 'backup-a-2026-12-02-0000.tar.gz', 'other'], 'backup-a-2026-12-03-0000.tar.gz', 2);

	eq(r, [['backup-a-2026-12-02-0000.tar.gz', 'backup-a-2026-12-03-0000.tar.gz'], ['backup-a-2026-12-01-0000.tar.gz']]);
	eq(B.remote_rotate(null, 'backup-a-2026-12-03-0000.tar.gz', 10), [['backup-a-2026-12-03-0000.tar.gz'], []]);
});

test('comparing configurations', () => {
	const before = {
		lan: { '.type': 'interface', '.name': 'lan', '.anonymous': false, '.index': 0, proto: 'static', ipaddr: '192.168.1.1' },
		cfg01: { '.type': 'rule', '.name': 'cfg01', '.anonymous': true, '.index': 1, name: 'a' },
		w: { '.type': 'wifi-iface', '.name': 'w', '.anonymous': false, '.index': 2, key: 'old-secret', ssid: 'Home' },
		gone: { '.type': 'interface', '.name': 'gone', '.anonymous': false, '.index': 3 },
	};
	const after = {
		lan: { '.type': 'interface', '.name': 'lan', '.anonymous': false, '.index': 0, proto: 'static', ipaddr: '192.168.2.1', dns: ['1.1.1.1'] },
		cfg99: { '.type': 'rule', '.name': 'cfg99', '.anonymous': true, '.index': 1, name: 'a' },
		w: { '.type': 'wifi-iface', '.name': 'w', '.anonymous': false, '.index': 2, key: 'new-secret', ssid: 'Home' },
		guest: { '.type': 'interface', '.name': 'guest', '.anonymous': false, '.index': 4 },
	};

	eq(B.diff_config(before, after), [
		{ section: 'gone', type: 'interface', change: 'removed' },
		{ section: 'lan', type: 'interface', option: 'ipaddr', change: 'changed', before: '192.168.1.1', after: '192.168.2.1' },
		{ section: 'lan', type: 'interface', option: 'dns', change: 'added', after: ['1.1.1.1'] },
		{ section: 'w', type: 'wifi-iface', option: 'key', change: 'changed', before: B.HIDDEN, after: B.HIDDEN },
		{ section: 'guest', type: 'interface', change: 'added' },
	], 'anonymous sections matched by type and position, secrets hidden');

	eq(B.changed_configs({ a: '1', b: '2', c: '3' }, { a: '1', b: '9', d: '4' }), ['b', 'c', 'd']);

	const v = B.compare_view({ network: [before, after], same: [before, before], extra: [null, { s: { '.type': 'x', '.name': 's', '.index': 0 } }] });

	eq(map(v.configs, (c) => [c.config, c.change, length(c.changes)]), [['extra', 'added', 1], ['network', 'changed', 5]]);
	eq(v.truncated, false);

	const many = {};

	for (let i = 0; i < B.COMPARE_MAX + 5; i++)
		many[`o${i}`] = `${i}`;

	const big = B.compare_view({ c: [{ s: { '.type': 't', '.name': 's', '.index': 0 } }, { s: { '.type': 't', '.name': 's', '.index': 0, ...many } }] });

	eq([length(big.configs[0].changes), big.truncated], [B.COMPARE_MAX, true]);
});

test('archive listing', () => {
	eq(B.archive_configs('etc/config/network\n./etc/config/https-dns-proxy\netc/passwd\netc/config/\n'),
		{ network: 'etc/config/network', 'https-dns-proxy': './etc/config/https-dns-proxy' });
});

done();
