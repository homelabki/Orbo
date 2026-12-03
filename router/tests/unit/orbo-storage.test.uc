// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives the rpcd plugin router/ucode/orbo-storage.uc (#77) against a fake router: status without
// any package, with block-mount, ksmbd and minidlna; mount turns automount on; eject unmounts a
// drive and refuses system devices and busy drives.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const GB = 1024 * 1024;

function router(pkgs) {
	const F = {
		wall: 1795350000,
		files: {
			'/proc/partitions': 'major minor #blocks name\n\n 254 0 122880 vda\n 254 1 16384 vda1\n 254 2 106496 vda2\n 8 0 62522712 sda\n 8 1 62521344 sda1\n',
			'/proc/mounts': '/dev/vda2 / ext4 rw 0 0\n/dev/vda1 /boot ext4 rw 0 0\n',
			'/proc/cmdline': 'root=/dev/vda2',
		},
		exec: {},
		links: { '/proc/1/exe': '/sbin/procd', '/usr/sbin/ksmbd.mountd': 'ksmbd.tools', '/sys/block/sda': '../devices/platform/xhci/usb2/2-1/2-1:1.0/host0/target0:0:0/0:0:0:0/block/sda' },
		system: [],
		// Processes (#241): by executable; ksmbd.mountd is a link to ksmbd-tools' one binary.
		listings: { '/proc': ['1', 'self'] },
		busy: {},
		uciconf: {},
	};

	if (pkgs.block) {
		F.exec['/sbin/block'] = true;
		F.uciconf.fstab = { cfg01: { '.type': 'global', '.name': 'cfg01', anon_mount: '0', auto_swap: '1' } };
	}

	if (pkgs.smb) {
		F.exec['/etc/init.d/ksmbd'] = true;
		push(F.listings['/proc'], '880');
		F.links['/proc/880/exe'] = '/usr/sbin/ksmbd.tools';
	}

	if (pkgs.dlna)
		F.exec['/etc/init.d/minidlna'] = true;

	F.popen = (cmd) => {
		if (cmd == '/sbin/block info 2>/dev/null')
			return { out: '/dev/sda1: UUID="6A3F-1C22" LABEL="Photos" VERSION="exFAT" TYPE="exfat"\n', rc: 0 };

		if (cmd == 'df -kP 2>/dev/null')
			return { out: 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 62504960 22487040 40017920 36% /mnt/sda1\n', rc: 0 };

		return null;
	};

	return F;
}

function plugged(F) {
	F.files['/proc/mounts'] += '/dev/sda1 /mnt/sda1 exfat rw 0 0\n';
}

global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	if (cmd == '/sbin/block mount >/dev/null 2>&1') {
		if (index(F.files['/proc/mounts'], '/dev/sda1 ') < 0)
			plugged(F);

		return 0;
	}

	const m = match(cmd, /^umount '([^']+)'/);

	if (m) {
		if (F.busy[m[1]])
			return 1;

		F.files['/proc/mounts'] = join('\n', filter(split(F.files['/proc/mounts'], '\n'), (l) => index(l, ` ${m[1]} `) < 0));
		return 0;
	}

	return 0;
};

const here = sourcepath(0, true);
global.FAKE = router({});
const api = loadfile(here + '/../../ucode/orbo-storage.uc')()['orbo.storage'];

function call(method, args) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => push(replies, { code: code ?? 0, data }),
	};
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

const SDA1 = { device: '/dev/sda1', label: 'Photos', fs: 'exfat', uuid: '6A3F-1C22', mount: '/mnt/sda1', size: 62504960 * 1024, free: 40017920 * 1024, usb: true };

test('nothing installed: the raw partition, no services', () => {
	global.FAKE = router({});
	eq(call('status'), { code: 0, data: {
		drives: [{ device: '/dev/sda1', mount: null, size: 62521344 * 1024, usb: true }],
		automount: false,
		smb: { installed: false, running: false },
		dlna: { installed: false, running: false },
	} });
	eq(global.FAKE.cmds, null, 'no block info or df without block-mount and mounts');
	eq(call('mount'), { code: 4, data: { error: { kind: 'not-found', message: 'block-mount is not installed', fields: { package: 'not-found' } } } });
});

test('mounted drive with ksmbd running, minidlna stopped', () => {
	global.FAKE = router({ block: true, smb: true, dlna: true });
	plugged(global.FAKE);
	const s = call('status').data;
	eq(s.drives, [SDA1]);
	eq(s.smb, { installed: true, running: true });
	eq(s.dlna, { installed: true, running: false });
	eq(global.FAKE.cmds, ['/sbin/block info 2>/dev/null', 'df -kP 2>/dev/null']);
});

test('mount: automount on, committed, block mount', () => {
	global.FAKE = router({ block: true });
	const r = call('mount');
	eq(r.code, 0);
	eq(r.data.automount, true);
	eq(r.data.drives, [SDA1]);
	eq(global.FAKE.uciconf.fstab.cfg01.anon_mount, '1');
	eq(global.FAKE.uciconf.fstab.cfg01.auto_mount, '1');
	eq(global.FAKE.commits, ['fstab']);
	ok('/sbin/block mount >/dev/null 2>&1' in global.FAKE.system);
});

test('eject: unmounts, refuses system devices, unknown and bad names', () => {
	global.FAKE = router({ block: true });
	plugged(global.FAKE);
	let r = call('eject', { device: '/dev/sda1' });
	eq(r.code, 0);
	eq(r.data.drives[0].mount, null);
	ok("umount '/mnt/sda1' >/dev/null 2>&1" in global.FAKE.system);

	eq(call('eject', { device: '/dev/vda2' }), { code: 4, data: { error: { kind: 'not-found', message: '/dev/vda2 is not a drive', fields: { device: 'not-found' } } } });
	eq(call('eject', { device: 'sda1 && reboot' }).data.error.fields, { device: 'bad-value' });
	eq(call('eject', {}).data.error, { kind: 'invalid', message: 'device must be a drive from status', fields: { device: 'required' } });
	ok(!length(filter(global.FAKE.system, (c) => index(c, "umount '/'") == 0 || index(c, "umount '/boot'") == 0)), 'never a system mount');
});

test('eject: busy drive is a conflict', () => {
	global.FAKE = router({ block: true });
	plugged(global.FAKE);
	global.FAKE.busy['/mnt/sda1'] = true;
	eq(call('eject', { device: '/dev/sda1' }), { code: 9, data: { error: { kind: 'conflict', message: '/mnt/sda1 is in use', fields: { device: 'in-use' } } } });
});

test('folders (#171): sub-folders of a drive or share, nothing else', () => {
	global.FAKE = router({ block: true, smb: true });
	plugged(global.FAKE);
	global.FAKE.dirs = { '/mnt/sda1': 1, '/mnt/sda1/Videos': 1, '/mnt/sda1/Music': 1, '/mnt/sda1/.Trashes': 1, '/srv/share': 1, '/srv/share/A': 1 };
	global.FAKE.lsdirs = true;
	global.FAKE.files['/mnt/sda1/notes.txt'] = 'x';
	global.FAKE.listings = { '/mnt/sda1': ['Videos', 'notes.txt', '.Trashes', 'Music'] };
	eq(call('folders', { path: '/mnt/sda1/' }), { code: 0, data: { path: '/mnt/sda1', folders: ['Music', 'Videos'] } });
	eq(call('folders', { path: '/mnt/sda1/Videos' }), { code: 0, data: { path: '/mnt/sda1/Videos', folders: [] } });
	eq(call('folders', { path: '/mnt/sda1/Nope' }).data.error.fields, { path: 'not-found' });
	eq(call('folders', { path: '/etc' }).data.error, { kind: 'invalid', message: 'path must be a drive or share folder', fields: { path: 'not-allowed' } });
	eq(call('folders', { path: '/mnt/sda1/../../etc' }).data.error.fields, { path: 'bad-value' });
	eq(call('folders', { path: '/mnt/sda10' }).data.error.fields, { path: 'not-allowed' });
	eq(call('folders', {}).data.error.fields, { path: 'required' });
	eq(call('folders', { path: '/srv/share' }).data.error.fields, { path: 'not-allowed' }, 'no share yet');
	global.FAKE.uciconf.ksmbd = { orbo_s: { '.type': 'share', '.name': 'orbo_s', name: 's', path: '/srv/share/' } };
	eq(call('folders', { path: '/srv/share' }), { code: 0, data: { path: '/srv/share', folders: ['A'] } });
});

done();
