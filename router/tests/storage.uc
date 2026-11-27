#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/storage.uc`, exit 0 = pass.
// Takes 1-2 minutes (package downloads from the official feed).
//
// USB storage sharing (#77) against the real rpcd, procd, ksmbd and minidlna:
//   1. orbo.storage without the packages: the drive list has the right shape and never a system
//      device (the VM has no USB disk), ksmbd and minidlna not installed, mount is not-found,
//      eject refuses the system disk
//   2. `apk add ksmbd-server` and `apk add minidlna` (what the install cards do); skipped with a note
//      when the feed has no kmod for this kernel, but plugin errors still fail
//   3. a ksmbd share `orbo_test` of /tmp/orbo-share and minidlna on with that media_dir, through
//      orbo.apply (stage → apply → keep): ksmbd.mountd runs and /var/etc/ksmbd/ksmbd.conf has the
//      share, minidlnad runs; then both removed again through orbo.apply
//   4. (#170) an SMB user and a share that asks for it: procd's reload trigger runs orbo-smb-users,
//      which writes the user to /etc/ksmbd/ksmbdpwd.db; ksmbd.conf has `valid users`; removing the
//      user removes the line again. (#171) `folders` lists a share's sub-folders.
// It removes both packages again at the end.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, access, readfile, mkdir, rmdir } from 'fs';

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

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

function session() {
	const s = conn.call('session', 'create', { timeout: 300 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['ksmbd', 'minidlna'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.storage', '*']] });
	return sid;
}

const sid = session();
const apply = (method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
const storage = (method, args) => conn.call('orbo.storage', method, { ...(args ?? {}), ubus_rpc_session: sid });

function apply_keep(what, ops) {
	let s = apply('stage', { ops, label: what });
	if (!check(`${what}: staged`, s?.state == 'staged', s))
		return false;
	s = apply('apply', { timeout: 60 });
	check(`${what}: confirming`, s?.state == 'confirming', s);
	s = apply('keep');
	return check(`${what}: kept`, s?.state == 'idle' && s?.last?.outcome == 'kept', s);
}

const SYSTEM = ['/', '/rom', '/overlay', '/boot'];

function shape_ok(s) {
	if (type(s?.drives) != 'array' || type(s?.automount) != 'bool' || type(s?.smb?.installed) != 'bool' || type(s?.dlna?.installed) != 'bool')
		return false;

	for (let d in s.drives)
		if (type(d.device) != 'string' || type(d.usb) != 'bool' || (d.mount != null && d.mount in SYSTEM))
			return false;

	return true;
}

/* 1. without the packages ────────────────────────────────────────────── */

const had_smb = access('/etc/init.d/ksmbd'), had_dlna = access('/etc/init.d/minidlna');
let s = storage('status');

check('status: shape, no system device', shape_ok(s), s);
note(`drives: ${sprintf('%J', s?.drives)}`);

if (had_smb || had_dlna)
	note('ksmbd or minidlna was already installed');
else
	check('status: ksmbd and minidlna not installed', s?.smb?.installed === false && s?.dlna?.installed === false, s);

if (access('/sbin/block'))
	note('block-mount is installed');
else
	check('mount without block-mount is refused', storage('mount') == null);

// The VM's own disk (root on vda/sda/mmcblk) is never a drive.
let root = null;

for (let l in split(readfile('/proc/mounts') ?? '', '\n')) {
	const f = split(l, ' ');

	if (f[1] == '/boot' || (f[1] == '/' && index(f[0], '/dev/') == 0) || (f[1] == '/rom' && index(f[0], '/dev/') == 0))
		root ??= f[0];
}

if (root && root != '/dev/root')
	check(`eject ${root} is refused`, storage('eject', { device: root }) == null);

check('eject of a bad name is refused', storage('eject', { device: '/dev/sda1;reboot' }) == null);

/* 2. install ─────────────────────────────────────────────────────────── */

if (!had_smb)
	note(sh('apk add ksmbd-server | tail -n 3'));

if (!had_dlna)
	note(sh('apk add minidlna | tail -n 3'));

const smb = access('/etc/init.d/ksmbd'), dlna = access('/etc/init.d/minidlna');

if (!smb)
	note('ksmbd-server could not be installed (no kmod-fs-ksmbd for this kernel in the feed?): SMB part skipped');

if (!dlna)
	note('minidlna could not be installed: DLNA part skipped');

s = storage('status');
check('status after install: shape', shape_ok(s), s);
check('status: installed flags', s?.smb?.installed === !!smb && s?.dlna?.installed === !!dlna, s);

/* 3. share through safe apply ───────────────────────────────────────────── */

const DIR = '/tmp/orbo-share';
const host = cursor().get_first('system', 'system', 'hostname') ?? 'OpenWrt';

mkdir(DIR, 0755);

if (smb || dlna) {
	const ops = [];

	if (smb)
		push(ops, {
			op: 'add', config: 'ksmbd', type: 'share', name: 'orbo_test',
			values: {
				name: 'orbo-test', path: DIR, read_only: 'no', guest_ok: 'yes', force_root: '1',
				create_mask: '0666', dir_mask: '0777', browseable: 'yes',
			},
		});

	if (dlna)
		push(ops, { op: 'set', config: 'minidlna', section: 'config', values: { enabled: '1', media_dir: [DIR], friendly_name: host } });

	apply_keep('Share on', ops);

	if (smb) {
		check('share committed', cursor().get('ksmbd', 'orbo_test', 'path') == DIR);
		wait_until('ksmbd.mountd running', () => storage('status')?.smb?.running, 30);
		const conf = wait_until('ksmbd.conf has the share', () => index(readfile('/var/etc/ksmbd/ksmbd.conf') ?? '', '[orbo-test]') >= 0, 10);

		if (conf)
			check('ksmbd.conf has the path', index(readfile('/var/etc/ksmbd/ksmbd.conf'), DIR) >= 0);
		else
			note(sh('cat /var/etc/ksmbd/ksmbd.conf; logread | grep -i ksmbd | tail -n 10'));
	}

	if (dlna) {
		check('minidlna enabled committed', cursor().get('minidlna', 'config', 'enabled') == '1');

		if (!wait_until('minidlnad running', () => storage('status')?.dlna?.running, 30))
			note(sh('logread | grep -i minidlna | tail -n 10'));
	}

	/* 4. SMB users (#170), folders (#171) */
	if (smb) {
		mkdir(`${DIR}/Videos`, 0755);
		const f = storage('folders', { path: DIR });
		check('folders lists the share\'s sub-folders', f?.path == DIR && 'Videos' in (f?.folders ?? []), f);
		check('folders refuses /etc', storage('folders', { path: '/etc' }) == null);
		rmdir(`${DIR}/Videos`);

		const HASH = 'iEb36u6PsRetBr3YMLdYbA==';
		const PWDB = '/etc/ksmbd/ksmbdpwd.db';

		apply_keep('SMB user', [
			{ op: 'add', config: 'ksmbd', type: 'orbo_user', name: 'user_orbotest', values: { name: 'orbotest', password_hash: HASH } },
			{ op: 'set', config: 'ksmbd', section: 'orbo_test', values: { guest_ok: 'no', users: 'orbotest' } },
		]);

		if (!wait_until('ksmbdpwd.db has the user', () => index(readfile(PWDB) ?? '', `orbotest:${HASH}\n`) >= 0, 20))
			note(sh('ls -l /etc/ksmbd /etc/rc.d | grep -i smb; logread | grep -i -e smb -e procd | tail -n 10'));

		wait_until('ksmbd.conf has valid users', () => match(readfile('/var/etc/ksmbd/ksmbd.conf') ?? '', /valid users = orbotest/), 10);
		check('the password file is private', index(sh(`ls -l ${PWDB}`), '-rw-------') == 0, sh(`ls -l ${PWDB}`));

		apply_keep('SMB user removed', [
			{ op: 'delete', config: 'ksmbd', section: 'user_orbotest' },
			{ op: 'set', config: 'ksmbd', section: 'orbo_test', values: { guest_ok: 'yes' } },
			{ op: 'delete', config: 'ksmbd', section: 'orbo_test', options: ['users'] },
		]);
		wait_until('ksmbdpwd.db without the user', () => index(readfile(PWDB) ?? '', 'orbotest:') < 0, 20);
	}

	const off = [];

	if (smb)
		push(off, { op: 'delete', config: 'ksmbd', section: 'orbo_test' });

	if (dlna)
		push(off, { op: 'set', config: 'minidlna', section: 'config', values: { enabled: '0' } });

	apply_keep('Share off', off);

	if (smb)
		check('share deleted', cursor().get('ksmbd', 'orbo_test') == null);

	if (dlna)
		wait_until('minidlnad stopped', () => storage('status')?.dlna?.running === false, 20);
}

rmdir(DIR);

/* cleanup ─────────────────────────────────────────────────────────────── */

if (!had_smb && smb) {
	note(sh('apk del ksmbd-server | tail -n 2'));
	sh('rm -f /etc/config/ksmbd /etc/config/ksmbd.apk-new');
}

if (!had_dlna && dlna) {
	note(sh('apk del minidlna | tail -n 2'));
	sh('rm -f /etc/config/minidlna /etc/config/minidlna.apk-new');
}

s = storage('status');
check('status after removal', shape_ok(s) && s.smb.installed === !!had_smb && s.dlna.installed === !!had_dlna, s);

conn.call('session', 'destroy', { ubus_rpc_session: sid });
printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
