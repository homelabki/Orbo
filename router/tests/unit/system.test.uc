// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.system (#66): the pure logic (router/lib/orbo/system.uc) and the rpcd plugin
// (router/ucode/orbo-system.uc) against a fake file system, uci and sysupgrade: the reboot
// schedule and its crontab line, chunked uploads within the RAM limit, the image check,
// sysupgrade keeping settings unless asked, the factory reset confirmation, the backup download.

'use strict';

import { test, eq, ok, done } from 't';
import * as S from 'orbo.system';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const DIR = '/tmp/orbo/system';
const T0 = 1795350000;	// Sun 22 Nov 2026, 12:20 UTC

global.FAKE = {
	wall: T0,
	append: true,
	files: {
		'/proc/meminfo': 'MemTotal: 1004000 kB\nMemAvailable: 409600 kB\n',
		'/etc/crontabs/root': '* * * * * /usr/libexec/orbo-traffic\n',
	},
	dirs: null,
	uciconf: {
		orbo: { main: { '.type': 'orbo' } },
		system: { cfg01: { '.type': 'system', hostname: 'orbo home' } },
	},
	sysupgrade_t: { out: '', rc: 0 },
};
global.FAKE.popen = (cmd) => {
	const F = global.FAKE;
	let m = match(cmd, /^\/sbin\/sysupgrade -k -b '([^']+)'/);

	if (m) {
		F.files[m[1]] = '\x1f\x8bBACKUP';
		return { out: 'Saving config files...\n', rc: 0 };
	}

	if (index(cmd, '/sbin/sysupgrade -T ') == 0)
		return F.sysupgrade_t;

	if (index(cmd, 'sha256sum ') == 0)
		return { out: `${'0123456789abcdef' + '0123456789abcdef' + '0123456789abcdef' + '0123456789abcdef'}  ${DIR}/upload\n`, rc: 0 };

	return null;
};
global.FAKE.system = [];
global.time = () => global.FAKE.wall;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-system.uc')()['orbo.system'];

function call(method, args) {
	const replies = [];
	const req = { args: { ...(args ?? {}) }, reply: (data, code) => push(replies, { code: code ?? 0, data }) };
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

/* ── pure logic ──────────────────────────────────────────────────────── */

test('schedule defaults and validation', () => {
	eq(S.schedule(null), { enabled: false, day: 'sun', time: '04:00' });
	eq(S.schedule({ enabled: '1', day: 'daily', time: '03:30' }), { enabled: true, day: 'daily', time: '03:30' });
	eq(S.schedule({ enabled: '1', day: 'someday', time: '25:00' }), { enabled: true, day: 'sun', time: '04:00' });
	eq(S.schedule_issues({ enabled: true, day: 'mon', time: '04:00' }), {});
	eq(S.schedule_issues({ enabled: 1, day: 'x', time: '4:00' }), { enabled: 'required', day: 'bad-value', time: 'bad-value' });
});

test('crontab line and merge keep everything else', () => {
	eq(S.cron_line({ enabled: true, day: 'sun', time: '04:05' }), `5 4 * * 0 ${S.REBOOT_CMD} ${S.CRON_TAG}`);
	eq(S.cron_line({ enabled: true, day: 'daily', time: '23:00' }), `0 23 * * * ${S.REBOOT_CMD} ${S.CRON_TAG}`);
	eq(S.cron_line({ enabled: false, day: 'sun', time: '04:00' }), null);

	const base = '* * * * * /usr/libexec/orbo-traffic\n';
	const on = S.crontab_merge(base, 'L # orbo-reboot');

	eq(on, base + 'L # orbo-reboot\n');
	eq(S.crontab_merge(on, 'M # orbo-reboot'), base + 'M # orbo-reboot\n', 'replaced, not added');
	eq(S.crontab_merge(on, null), base, 'removed');
	eq(S.crontab_merge(null, null), '');
});

test('next run, in local time', () => {
	const lt = gmtime, tl = timegm;	// a router on UTC
	const sun = S.next_run({ enabled: true, day: 'sun', time: '04:00' }, T0, lt, tl);

	eq([gmtime(sun).wday, gmtime(sun).mday, gmtime(sun).hour], [7, 29, 4], 'next Sunday, not today');
	eq(gmtime(S.next_run({ enabled: true, day: 'sun', time: '13:00' }, T0, lt, tl)).mday, 22, 'later today');
	eq(gmtime(S.next_run({ enabled: true, day: 'wed', time: '04:00' }, T0, lt, tl)).mday, 25);

	const daily = S.next_run({ enabled: true, day: 'daily', time: '04:00' }, T0, lt, tl);

	eq([gmtime(daily).mday, gmtime(daily).hour], [23, 4], 'tomorrow, since 04:00 today has passed');
	eq(S.next_run({ enabled: false, day: 'sun', time: '04:00' }, T0, lt, tl), null);
});

test('RAM limit and upload checks', () => {
	eq(S.mem_available('MemAvailable:     409600 kB\n'), 409600 * 1024);
	eq(S.upload_max('MemAvailable: 409600 kB'), 409600 * 1024 - S.RAM_HEADROOM);
	eq(S.upload_max('MemAvailable: 1024 kB'), 0);
	eq(S.start_issues({ kind: 'firmware', size: 1000 }, 2000), [{}, null]);
	eq(S.start_issues({ kind: 'firmware', size: 3000 }, 2000), [{ size: 'too-long' }, { max: 2000 }]);
	eq(S.start_issues({ kind: 'backup', size: S.BACKUP_MAX + 1 }, 1e9), [{ size: 'too-long' }, { max: S.BACKUP_MAX }]);
	eq(S.start_issues({ kind: 'other', size: 1 }, 1e9), [{ kind: 'bad-value' }, null]);
	eq(S.start_issues({ kind: 'backup', size: 0 }, 1e9), [{ size: 'required' }, null]);
});

test('image check output', () => {
	eq(S.check_result('Image check failed.\nDevice foo not supported by this image\n', 1),
		{ ok: false, messages: ['Device foo not supported by this image'] });
	eq(S.check_result('', 0), { ok: true, messages: [] });
	eq(S.backup_name('orbo home', T0, gmtime), 'backup-orbo-home-2026-11-22.tar.gz');
});

test('luci: ports from uhttpd.main only when LuCI is there (#201)', () => {
	eq(S.listen_port(['0.0.0.0:80', '[::]:80']), 80);
	eq(S.listen_port('0.0.0.0:8080'), 8080);
	eq(S.listen_port('443'), 443);
	eq(S.listen_port(['bogus', '[::]:81']), 81);
	eq(S.listen_port(null), null);
	eq(S.listen_port([]), null);
	eq(S.luci_view(false, { listen_http: ['0.0.0.0:80'] }), { installed: false, http_port: null, https_port: null });
	eq(S.luci_view(true, { listen_http: ['0.0.0.0:80', '[::]:80'], listen_https: ['0.0.0.0:443'] }),
		{ installed: true, http_port: 80, https_port: 443 });
	eq(S.luci_view(true, null), { installed: true, http_port: null, https_port: null });
});

/* ── plugin ──────────────────────────────────────────────────────────── */

test('status: limits, no upload, schedule off', () => {
	const s = call('status').data;

	eq([s.upload_max, s.chunk_max, s.backup_max, s.upload], [409600 * 1024 - S.RAM_HEADROOM, S.CHUNK_MAX, S.BACKUP_MAX, null]);
	eq(s.reboot, { enabled: false, day: 'sun', time: '04:00' });
});

test('status: uhttpd on port 80 without LuCI is not LuCI (#201)', () => {
	const F = global.FAKE;

	F.uciconf.uhttpd = { main: { '.type': 'uhttpd', listen_http: ['0.0.0.0:80', '[::]:80'], home: '/www' } };
	eq(call('status').data.luci, { installed: false, http_port: null, https_port: null });

	F.files['/www/cgi-bin/luci'] = '#!/usr/bin/env ucode\n';
	F.uciconf.uhttpd.main.listen_https = ['0.0.0.0:8443'];
	eq(call('status').data.luci, { installed: true, http_port: 80, https_port: 8443 });
	eq(F.uciconf.uhttpd.main, { '.type': 'uhttpd', listen_http: ['0.0.0.0:80', '[::]:80'], home: '/www', listen_https: ['0.0.0.0:8443'] }, 'uhttpd.main untouched');

	delete F.files['/www/cgi-bin/luci'];
	delete F.uciconf.uhttpd;
});

test('backup returns the archive in base64 and leaves nothing behind', () => {
	const r = call('backup').data;

	eq([r.name, r.size, b64dec(r.data)], [S.backup_name('orbo home', T0, localtime), 8, '\x1f\x8bBACKUP']);
	eq(global.FAKE.files[`${DIR}/backup.tar.gz`], null);
});

test('setSchedule writes orbo.reboot and one crontab line', () => {
	const r = call('setSchedule', { enabled: true, day: 'sun', time: '04:00' });

	eq(r.code, 0);
	eq([r.data.enabled, r.data.day, r.data.time, type(r.data.next)], [true, 'sun', '04:00', 'int']);
	eq(global.FAKE.uciconf.orbo.reboot, { '.type': 'reboot', enabled: '1', day: 'sun', time: '04:00' });
	eq(global.FAKE.files['/etc/crontabs/root'],
		`* * * * * /usr/libexec/orbo-traffic\n0 4 * * 0 ${S.REBOOT_CMD} ${S.CRON_TAG}\n`);
	ok(global.FAKE.files['/etc/crontabs/cron.update'] != null, 'crond told to re-read');

	call('setSchedule', { enabled: false, day: 'sun', time: '04:00' });
	eq(global.FAKE.files['/etc/crontabs/root'], '* * * * * /usr/libexec/orbo-traffic\n', 'line removed, others kept');

	const bad = call('setSchedule', { enabled: true, day: 'someday', time: '4' });

	eq([bad.code, bad.data.error.fields], [2, { day: 'bad-value', time: 'bad-value' }]);
});

test('uploads: RAM limit, offsets, completion', () => {
	const big = call('uploadStart', { kind: 'firmware', size: 409600 * 1024 });

	eq([big.code, big.data.error.fields, big.data.error.params], [2, { size: 'too-long' }, { max: 409600 * 1024 - S.RAM_HEADROOM }]);

	const st = call('uploadStart', { kind: 'firmware', size: 10 }).data;

	eq(st, { kind: 'firmware', state: 'receiving', size: 10, received: 0 });

	eq(call('uploadChunk', { offset: 3, data: b64enc('abc') }).data.error.fields, { offset: 'bad-value' });
	eq(call('uploadChunk', { offset: 0, data: '' }).data.error.fields, { data: 'required' });
	eq(call('uploadChunk', { offset: 0, data: b64enc('0123456789AB') }).data.error.fields, { data: 'too-long' });

	eq(call('uploadChunk', { offset: 0, data: b64enc('01234') }).data.received, 5);

	const done_ = call('uploadChunk', { offset: 5, data: b64enc('56789') }).data;

	eq([done_.state, done_.received, length(done_.sha256)], ['complete', 10, 64]);
	eq(global.FAKE.files[`${DIR}/upload`], '0123456789');

	eq(call('uploadChunk', { offset: 10, data: b64enc('x') }).data.error.fields, { upload: 'none' }, 'nothing more after completion');
});

test('sysupgrade needs a passing check and keeps settings by default', () => {
	eq(call('sysupgrade', {}).data.error.fields, { check: 'required' });

	global.FAKE.sysupgrade_t = { out: 'Image check failed.\nDevice orbo,home not supported by this image\n', rc: 1 };

	const bad = call('firmwareCheck').data;

	eq(bad.check, { ok: false, messages: ['Device orbo,home not supported by this image'] });
	eq(call('sysupgrade', {}).data.error.fields, { check: 'rejected' });

	global.FAKE.sysupgrade_t = { out: '', rc: 0 };
	eq(call('firmwareCheck').data.check, { ok: true, messages: [] });

	global.FAKE.system = [];

	const r = call('sysupgrade', {}).data;

	eq(r.state, 'flashing');
	eq(global.FAKE.system, [`(sleep 3; exec /sbin/sysupgrade '${DIR}/upload') </dev/null >/dev/null 2>&1 &`], 'no -n');
});

test('sysupgrade without settings, cancel, backup uploads must be gzip', () => {
	call('uploadStart', { kind: 'firmware', size: 2 });
	call('uploadChunk', { offset: 0, data: b64enc('ab') });
	call('firmwareCheck');
	global.FAKE.system = [];
	call('sysupgrade', { wipe: true });
	eq(global.FAKE.system, [`(sleep 3; exec /sbin/sysupgrade -n '${DIR}/upload') </dev/null >/dev/null 2>&1 &`]);

	eq(call('uploadCancel').data.upload, null);
	eq(global.FAKE.files[`${DIR}/upload`], null);

	call('uploadStart', { kind: 'backup', size: 3 });

	const r = call('uploadChunk', { offset: 0, data: b64enc('abc') });

	eq([r.code, r.data.error.fields], [2, { data: 'bad-value' }]);
	eq(call('status').data.upload, null, 'dropped');

	call('uploadStart', { kind: 'backup', size: 4 });
	eq(call('uploadChunk', { offset: 0, data: b64enc('\x1f\x8bOK') }).data.state, 'complete');
	eq(call('firmwareCheck').data.error.fields, { upload: 'none' }, 'a backup is not an image');
});

test('setQuick saves orbo.main.quick directly (#204)', () => {
	eq(S.quick_issues(['guest-wifi', 'pause:*', 'adblock', 'vpn-server']), {});
	eq(S.quick_issues(['pause:kids_1']), {});
	eq(S.quick_issues([]), {});
	eq(S.quick_issues(null), { quick: 'required' });
	eq(S.quick_issues(['adblock', 'adblock']), { quick: 'bad-value' }, 'no duplicates');
	eq(S.quick_issues(['pause-kids']), { quick: 'bad-value' }, 'old Settings ids are the UI\'s to migrate');
	eq(S.quick_issues(['pause:a b']), { quick: 'bad-value' });
	eq(S.quick_issues(['main-wifi', 'tailscale', 'upnp', 'vpn-client:orbo_vpnc1']), {}, 'more toggles (#307)');
	eq(S.quick_issues(['vpn-client:']), { quick: 'bad-value' });
	eq(S.quick_issues(['guest-wifi', 'adblock', 'vpn-server', 'pause:*', 'pause:x', 'main-wifi', 'tailscale', 'upnp']), {}, 'eight (#307)');
	eq(S.quick_issues(['guest-wifi', 'adblock', 'vpn-server', 'pause:*', 'pause:x', 'main-wifi', 'tailscale', 'upnp', 'pause:y']), { quick: 'too-many' });

	global.FAKE.commits = [];
	const r = call('setQuick', { quick: ['adblock', 'pause:kids'] });

	eq([r.code, r.data], [0, { quick: ['adblock', 'pause:kids'] }]);
	eq(global.FAKE.uciconf.orbo.main.quick, ['adblock', 'pause:kids']);
	eq(global.FAKE.commits, ['orbo'], 'committed, not staged');

	eq(call('setQuick', { quick: [] }).data, { quick: [] });
	eq(global.FAKE.uciconf.orbo.main.quick, ['none'], 'none chosen');

	const bad = call('setQuick', { quick: ['wifi'] });

	eq([bad.code, bad.data.error.fields], [2, { quick: 'bad-value' }]);
	eq(global.FAKE.uciconf.orbo.main.quick, ['none'], 'unchanged');
});

test('factory reset needs the confirmation word', () => {
	global.FAKE.system = [];
	eq(call('factoryReset', {}).data.error.fields, { confirm: 'required' });
	eq(global.FAKE.system, []);
	eq(call('factoryReset', { confirm: 'factory-reset' }).data, { resetting: true });
	ok(index(global.FAKE.system[0], 'firstboot -y') > 0);
	eq(call('restartWifi').data, { restarting: true });
});

done();
