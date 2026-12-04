#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/backup.uc`, exit 0 = pass.
//
// Automatic backups (#255) against the real rpcd, sysupgrade, crond, orbo.apply and uclient-fetch:
//   1. the defaults from uci-defaults (weekly, before each apply, cron line), history on flash
//      (the VM has no USB drive)
//   2. "Back up now": a full sysupgrade archive in /etc/orbo-backups, skipped when unchanged
//   3. a safe apply (stage → apply → keep) takes a copy of /etc/config first, labelled; compare
//      shows the option that changed; restore stages it, discarded
//   4. a WebDAV remote on the host test server (ORBO_TEST_HTTP/dav, Basic auth): the secrets stay
//      out of UCI, the crontab follows the schedule, "Back up now" sends the copy (201 Created)
//   5. encryption with ccrypt when the feed has it (apk add): the server gets a .cpt that
//      ccrypt -d turns back into the local archive
//   6. download, remove, the size cap, and the defaults back.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { readfile, popen, stat, access } from 'fs';

const HTTP = getenv('ORBO_TEST_HTTP') ?? 'http://10.0.2.2:8080';
const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function note(msg) {
	printf('note %s\n', msg);
}

function sh(cmd) {
	const p = popen(cmd + ' 2>&1', 'r');
	const out = p.read('all');
	p.close();
	return out;
}

const bk = (method, args) => conn.call('orbo.backup', method, args ?? {});

function dav_list() {
	try {
		return json(sh(`uclient-fetch -q -O - ${HTTP}/dav/`));
	}
	catch (e) {
		return null;
	}
}

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

const DEFAULTS = {
	schedule: 'weekly', day: 'sun', time: '03:30', before_apply: true, usb: true, local_max: 256,
	remote: { type: 'none', url: '', user: '', keep: 10, encrypt: false },
};

/* 1. defaults ──────────────────────────────────────────────────────────── */

let st = bk('status');

check('status answers', type(st?.backups) == 'array' && st?.where == 'flash' && st?.usb == null, st);
check('defaults: weekly, before each apply, 256 KB on flash, no remote',
	st?.settings?.schedule == 'weekly' && st.settings.before_apply === true && st.settings.local_max == 256 &&
	st.settings.remote?.type == 'none', st?.settings);
check('the cron line from uci-defaults', index(readfile('/etc/crontabs/root') ?? '', '30 3 * * 0 /usr/libexec/orbo-backup take scheduled # orbo-backup') >= 0,
	readfile('/etc/crontabs/root'));
check('next scheduled copy', type(st?.next) == 'int' && st.next > time(), st?.next);
check('flash free space known', type(st?.flash?.free) == 'int' && st.flash.free > 0, st?.flash);

/* 2. back up now ───────────────────────────────────────────────────────── */

let r = bk('take');

check('take: a full copy on flash', r?.entry?.reason == 'manual' && r.entry.full === true && r.entry.where == 'flash' && r.entry.size > 100, r ?? conn.error());

const manual = r?.entry?.id;
const file = `/etc/orbo-backups/${manual}.tar.gz`;

check('the archive is a sysupgrade backup with Orbo\'s config', index(sh(`tar -tzf ${file}`), 'etc/config/orbo') >= 0, sh(`ls -l /etc/orbo-backups`));
check('the history is private', (stat('/etc/orbo-backups')?.perm?.other_read === false) && (stat(file)?.perm?.other_read === false), stat(file)?.perm);
r = bk('take');
check('take again: unchanged, no new copy', r?.skipped == 'unchanged' && length(r?.status?.backups) == length(bk('status').backups), r);

/* 3. before a safe apply ───────────────────────────────────────────────── */

const ses = conn.call('session', 'create', { timeout: 300 });
const sid = ses.ubus_rpc_session;
const objects = [];

for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
	push(objects, [c, 'read'], [c, 'write']);

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });

const apply = (method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
// Not the configuration of the newest copy, so the copy before the apply is not skipped as unchanged.
sh("echo '# backup test 0' >> /etc/config/orbo");

const before = length(bk('status').backups);

let s = apply('stage', { ops: [{ op: 'set', config: 'orbo', section: 'main', values: { backup_test: '1' } }], label: 'Backup test' });

check('stage a change', s?.state == 'staged', s);
s = apply('apply', { timeout: 60 });
check('apply', s?.state == 'confirming', s);
s = apply('keep');
check('keep', s?.state == 'idle' && s?.last?.outcome == 'kept', s);

st = bk('status');

const pre = st?.backups?.[0];

check('a copy was taken before the apply, labelled', length(st?.backups) == before + 1 && pre?.reason == 'apply' && pre?.label == 'Backup test' && pre?.full === false, st?.backups);
check('it holds /etc/config only', sh(`tar -tzf /etc/orbo-backups/${pre?.id}.tar.gz | grep -v '^etc/config/' | grep -v '^etc/$' | grep -v '^etc/config/$'`) == '',
	sh(`tar -tzf /etc/orbo-backups/${pre?.id}.tar.gz`));

const cmp = bk('compare', { id: pre?.id });

check('compare: orbo.main.backup_test added since the copy', cmp?.against == 'current' &&
	length(filter(cmp?.configs ?? [], (c) => c.config == 'orbo' && length(filter(c.changes, (x) => x.section == 'main' && x.option == 'backup_test' && x.change == 'added' && x.after == '1')))) == 1, cmp);

const restored = bk('restore', { id: pre?.id, ubus_rpc_session: sid });

check('restore stages the copy through safe apply', restored?.status?.state == 'staged' && 'orbo' in (restored?.configs ?? []), restored ?? conn.error());

const diff = apply('diff');

check('the staged restore removes the option again', index(sprintf('%J', diff), 'backup_test') >= 0, diff);
apply('discard');

// Put it back as it was (directly: not a network change).
const c = cursor();

c.delete('orbo', 'main', 'backup_test');
c.commit('orbo');

/* 4. WebDAV remote ─────────────────────────────────────────────────────── */

r = bk('configure', { ...DEFAULTS, schedule: 'daily', time: '04:15', remote: { type: 'webdav', url: `${HTTP}/dav`, user: 'me', password: 'secret', keep: 2, encrypt: false } });
check('configure a WebDAV remote', r?.settings?.remote?.type == 'webdav' && r.settings.remote.password_set === true, r ?? conn.error());
check('no password in UCI', index(sh('uci show orbo.backup'), 'secret') < 0, sh('uci show orbo.backup'));
check('the secrets file is private', stat('/etc/orbo/backup.json')?.perm?.other_read === false && index(readfile('/etc/orbo/backup.json') ?? '', 'secret') >= 0);
check('the crontab follows the schedule', index(readfile('/etc/crontabs/root') ?? '', '15 4 * * * /usr/libexec/orbo-backup take scheduled # orbo-backup') >= 0 &&
	length(match(readfile('/etc/crontabs/root'), /# orbo-backup/g) ?? []) == 1, readfile('/etc/crontabs/root'));

r = bk('configure', { ...DEFAULTS, remote: { type: 'webdav', url: 'ftp://nope', encrypt: false } });
check('a bad address is refused', r == null && conn.error(true) == 2, conn.error());

// Something new, so take makes a copy, which is sent detached.
sh("echo '# backup test' >> /etc/config/orbo");
r = bk('take');
check('take with a remote', r?.entry?.id != null, r);

let names = wait_until('the copy reaches the WebDAV server', () => {
	const l = dav_list();
	return l && length(keys(l)) ? l : null;
}, 30);

check('named backup-<host>-<date>.tar.gz', names && match(keys(names)[0], /^backup-[A-Za-z0-9._-]+-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}\.tar\.gz$/), names);
st = wait_until('the remote result', () => { const x = bk('status'); return x?.remote_last?.running ? null : x; }, 20);
check('remote_last ok', st?.remote_last?.ok === true && st.remote_last.type == 'webdav', st?.remote_last);

r = bk('configure', { ...DEFAULTS, remote: { type: 'webdav', url: `${HTTP}/dav`, user: 'me', password: 'wrong', encrypt: false } });
sh("echo '# backup test 2' >> /etc/config/orbo");
bk('take');
st = wait_until('a refused copy is reported', () => { const x = bk('status'); return (x?.remote_last && !x.remote_last.running && x.remote_last.ok === false) ? x : null; }, 30);
check('wrong password: HTTP 401 reported', index(st?.remote_last?.error ?? '', '401') >= 0, st?.remote_last);

/* 5. encryption ────────────────────────────────────────────────────────── */

if (!access('/usr/bin/ccrypt'))
	sh('apk update >/dev/null 2>&1; apk add ccrypt');

if (access('/usr/bin/ccrypt')) {
	r = bk('configure', { ...DEFAULTS, remote: { type: 'webdav', url: `${HTTP}/dav`, user: 'me', password: 'secret', keep: 10, encrypt: true, passphrase: 'correct horse battery' } });
	check('configure encryption', r?.settings?.remote?.encrypt === true && r.settings.remote.passphrase_set === true && r.tools?.ccrypt === true, r ?? conn.error());
	sh("echo '# backup test 3' >> /etc/config/orbo");
	r = bk('take');

	const id = r?.entry?.id;
	const enc = wait_until('the encrypted copy reaches the server', () => {
		for (let n in keys(dav_list() ?? {}))
			if (match(n, /\.tar\.gz\.cpt$/))
				return n;
		return null;
	}, 30);

	if (enc) {
		sh(`uclient-fetch -q -O /tmp/orbo-bk.cpt ${HTTP}/dav/${enc}`);
		check('the server copy is not readable as gzip', sh('tar -tzf /tmp/orbo-bk.cpt >/dev/null 2>&1 && echo readable') == '');
		sh("printf 'correct horse battery\\n' > /tmp/orbo-bk.key");
		sh('ccrypt -d -k /tmp/orbo-bk.key < /tmp/orbo-bk.cpt > /tmp/orbo-bk.tar.gz');
		check('ccrypt -d gives back the local archive', sh(`cmp /tmp/orbo-bk.tar.gz /etc/orbo-backups/${id}.tar.gz && echo same`) == 'same\n');
		sh('rm -f /tmp/orbo-bk.cpt /tmp/orbo-bk.key /tmp/orbo-bk.tar.gz');
	}

	sh('apk del ccrypt >/dev/null 2>&1');
}
else
	note('ccrypt is not in the feed for this image: encryption not tested');

/* 6. download, remove, size cap, defaults ─────────────────────────────── */

const dl = bk('download', { id: manual });

check('download: the archive, base64', dl?.size == stat(file)?.size && b64dec(dl?.data ?? '') == readfile(file), [dl?.name, dl?.size]);
r = bk('remove', { id: manual });
check('remove', r != null && !length(filter(r?.backups ?? [], (e) => e.id == manual)) && !access(file), r ?? conn.error());
bk('remove', { id: manual });
check('remove again: not found', conn.error(true) == 4, conn.error());

r = bk('configure', { ...DEFAULTS, local_max: 64 });
check('a smaller cap drops the oldest copies', r?.flash?.used <= 64 * 1024 || length(r?.backups) == 1, r?.flash);
check('remote off: the secrets file is gone', !access('/etc/orbo/backup.json'));

sh("sed -i '/^# backup test/d' /etc/config/orbo");
r = bk('configure', DEFAULTS);
check('defaults back, with the weekly line', index(readfile('/etc/crontabs/root') ?? '', '30 3 * * 0 /usr/libexec/orbo-backup take scheduled # orbo-backup') >= 0, r?.settings);

conn.call('session', 'destroy', { ubus_rpc_session: sid });
exit(failures ? 1 : 0);
