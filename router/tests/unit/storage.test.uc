// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.storage (#77): /proc/mounts, /proc/partitions, `block info` and `df -kP` parsing, system
// disks and the drive list.

'use strict';

import { test, eq, ok, done } from 't';
import * as S from 'orbo.storage';

const PARTS = `major minor  #blocks  name

  31        0       1024 mtdblock0
 254        0     122880 vda
 254        1      16384 vda1
 254        2     106496 vda2
   7        0      89600 loop0
   8        0   62522712 sda
   8        1   62521344 sda1
   8       16    7814037 sdb
   8       32   31260672 sdc
   8       33          1 sdc1
   8       37   31260000 sdc5
   8       38    2097152 sdc6
 179        0    7634944 mmcblk0
 179        1      65536 mmcblk0p1
 179        2    7569408 mmcblk0p2
 179       32       4096 mmcblk0boot0
 251        0     262144 zram0
`;

const MOUNTS = `/dev/root /rom squashfs ro,relatime 0 0
proc /proc proc rw,nosuid,nodev,noexec,noatime 0 0
overlayfs:/overlay / overlay rw,noatime,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work 0 0
/dev/loop0 /overlay f2fs rw,lazytime,noatime 0 0
/dev/vda1 /boot ext4 rw,noatime 0 0
/dev/vda1 /boot ext4 rw,noatime 0 0
tmpfs /tmp tmpfs rw,nosuid,nodev,noatime 0 0
/dev/sda1 /mnt/sda1 exfat rw,relatime 0 0
/dev/sdc5 /mnt/My\\040Disk vfat rw,relatime 0 0
`;

const INFO = `/dev/loop0: UUID="2b1f" LABEL="rootfs_data" VERSION="1.16" MOUNT="/overlay" TYPE="f2fs"
/dev/sda1: UUID="6A3F-1C22" LABEL="Photos" VERSION="exFAT" MOUNT="/mnt/sda1" TYPE="exfat"
/dev/sdb: UUID="9e1c-11" VERSION="1.0" TYPE="ext4"
/dev/sdc5: UUID="AB12-CD34" LABEL="" TYPE="vfat"
/dev/sdc6: UUID="55aa" TYPE="swap"
`;

const DF = `Filesystem           1024-blocks    Used Available Capacity Mounted on
/dev/root                 4352      4352         0 100% /rom
tmpfs                   245136       172    244964   0% /tmp
/dev/sda1             62504960  22487040  40017920  36% /mnt/sda1
/dev/sdc5             31244288   1000000  30244288   3% /mnt/My Disk
`;

test('parse_mounts unescapes octal', () => {
	const m = S.parse_mounts(MOUNTS);
	eq(m[0], { device: '/dev/root', mount: '/rom', fs: 'squashfs' });
	eq(m[8], { device: '/dev/sdc5', mount: '/mnt/My Disk', fs: 'vfat' });
	eq(length(S.parse_mounts('')), 0);
});

test('parse_partitions skips the header', () => {
	const p = S.parse_partitions(PARTS);
	eq(p[0], { major: 31, minor: 0, blocks: 1024, name: 'mtdblock0' });
	eq(length(p), 17);
});

test('parse_block_info', () => {
	const i = S.parse_block_info(INFO);
	eq(i['/dev/sda1'], { UUID: '6A3F-1C22', LABEL: 'Photos', VERSION: 'exFAT', MOUNT: '/mnt/sda1', TYPE: 'exfat' });
	eq(i['/dev/sdc5'].LABEL, '');
	eq(S.parse_block_info(null), {});
});

test('parse_df: bytes, mount points with spaces', () => {
	const d = S.parse_df(DF);
	eq(d['/mnt/sda1'], { size: 62504960 * 1024, free: 40017920 * 1024 });
	eq(d['/mnt/My Disk'].free, 30244288 * 1024);
	eq(d['Mounted on'], null, 'header');
});

test('disk_of and candidate', () => {
	eq(map(['sda1', '/dev/sdb', 'mmcblk0p2', 'nvme0n1p3', 'vda2', 'mmcblk0boot0', 'sdaa12'], S.disk_of),
		['sda', 'sdb', 'mmcblk0', 'nvme0n1', 'vda', 'mmcblk0', 'sdaa']);
	eq(map(['sda1', 'sdb', 'vda', 'nvme0n1p1', 'mmcblk1p1', 'mtdblock3', 'ubiblock0_1', 'loop0', 'zram0', 'ram0', 'mmcblk0boot0', 'dm-0'], S.candidate),
		[true, true, true, true, true, false, false, false, false, false, false, false]);
});

test('system disks: /boot device, stat numbers, root= argument', () => {
	const m = S.parse_mounts(MOUNTS), p = S.parse_partitions(PARTS);
	eq(S.system_disks(m, p, [], ''), { loop0: true, vda: true }, '/boot on vda1, overlay on loop0; /dev/root left out');
	eq(S.system_disks([], p, ['179:2'], ''), { mmcblk0: true }, 'stat of / gives mmcblk0p2');
	eq(S.system_disks([], p, [], 'console=ttyAMA0 root=/dev/mmcblk0p2 rootwait'), { mmcblk0: true });
	eq(S.system_disks([], p, [], 'root=PARTUUID=1234-02'), {});
});

test('drives: USB partitions and a superfloppy, never the system disks', () => {
	const m = S.parse_mounts(MOUNTS), p = S.parse_partitions(PARTS);
	const sys = S.system_disks(m, p, ['179:2'], '');
	const list = S.drives(p, m, S.parse_block_info(INFO), S.parse_df(DF), sys, { sda: true, sdb: true });

	eq(list, [
		{ device: '/dev/sda1', label: 'Photos', fs: 'exfat', uuid: '6A3F-1C22', mount: '/mnt/sda1', size: 62504960 * 1024, free: 40017920 * 1024, usb: true },
		{ device: '/dev/sdb', fs: 'ext4', uuid: '9e1c-11', mount: null, size: 7814037 * 1024, usb: true },
		{ device: '/dev/sdc5', fs: 'vfat', uuid: 'AB12-CD34', mount: '/mnt/My Disk', size: 31244288 * 1024, free: 30244288 * 1024, usb: false },
	]);
	ok(!length(filter(list, (d) => match(d.device, /vda|mmcblk0|mtd|loop|zram/))), 'no system device');
});

test('drives: without block-mount the file system comes from /proc/mounts', () => {
	const p = S.parse_partitions('8 0 1000 sda\n8 1 999 sda1\n');
	const m = S.parse_mounts('/dev/sda1 /mnt/sda1 vfat rw 0 0\n');
	eq(S.drives(p, m, {}, {}, {}, {}), [{ device: '/dev/sda1', fs: 'vfat', mount: '/mnt/sda1', size: 999 * 1024, usb: false }]);
});

test('mounts_of: deepest first, once', () => {
	const m = S.parse_mounts('/dev/sda1 /mnt/sda1 exfat rw 0 0\n/dev/sda1 /mnt/sda1/x exfat rw 0 0\n/dev/sda1 /mnt/sda1 exfat rw 0 0\n');
	eq(S.mounts_of(m, '/dev/sda1'), ['/mnt/sda1/x', '/mnt/sda1']);
	eq(S.mounts_of(m, '/dev/sdb1'), []);
});

test('shquote and device_issue', () => {
	eq(S.shquote("/mnt/it's"), "'/mnt/it'\\''s'");
	eq(S.device_issue(null), { device: 'required' });
	eq(S.device_issue('/dev/sda1; reboot'), { device: 'bad-value' });
	eq(S.device_issue(7), { device: 'bad-value' });
	eq(S.device_issue('/dev/sda1'), null);
});

/* ── SMB users (#170) ── */

const H = 'iEb36u6PsRetBr3YMLdYbA==';

test('smb_users: orbo_user sections with a valid name and NT hash, first name wins', () => {
	eq(S.smb_users([
		{ '.type': 'globals' },
		{ '.type': 'orbo_user', name: 'anna', password_hash: H },
		{ '.type': 'orbo_user', name: 'Anna', password_hash: H },
		{ '.type': 'orbo_user', name: 'bad name', password_hash: H },
		{ '.type': 'orbo_user', name: 'bob', password_hash: 'short' },
		{ '.type': 'orbo_user', name: 'carl', password_hash: 'iEb36u6PsRetBr3YMLdYbB==' },
		{ '.type': 'share', name: 'x', password_hash: H },
		{ '.type': 'orbo_user', name: 'dan.k', password_hash: H },
	]), [{ name: 'anna', hash: H }, { name: 'dan.k', hash: H }]);
	eq(S.smb_users(null), []);
});

test('pwdb: replaces Orbo\'s lines, keeps the others', () => {
	const old = `admin:${H}\nanna:OLDOLDOLDOLDOLDOLDOLDA==\ngone:${H}\n`;
	eq(S.pwdb(old, ['anna', 'gone'], [{ name: 'anna', hash: H }, { name: 'eve', hash: H }]), {
		text: `admin:${H}\nanna:${H}\neve:${H}\n`, names: ['anna', 'eve'],
	});
	eq(S.pwdb(`anna:${H}\n`, ['anna'], []), { text: '', names: [] });
	eq(S.pwdb(null, null, []), { text: '', names: [] });
	eq(S.names_of('anna\n\nbad name\neve\n'), ['anna', 'eve']);
});

/* ── DLNA folders (#171) ── */

test('folder_issue and folder_names', () => {
	const roots = ['/mnt/sda1', '/srv/x'];
	eq(S.folder_issue('/mnt/sda1', roots), null);
	eq(S.folder_issue('/mnt/sda1/Videos/2024/', roots), null);
	eq(S.folder_issue('/srv/x/a', roots), null);
	eq(S.folder_issue('/mnt/sda10', roots), { path: 'not-allowed' });
	eq(S.folder_issue('/', roots), { path: 'not-allowed' });
	eq(S.folder_issue('/mnt/sda1/./x', roots), { path: 'bad-value' });
	eq(S.folder_issue('mnt/sda1', roots), { path: 'bad-value' });
	eq(S.folder_issue('/mnt/sda1/a\nb', roots), { path: 'bad-value' });
	eq(S.folder_issue(3, roots), { path: 'bad-value' });
	eq(S.folder_issue('', roots), { path: 'required' });
	eq(S.folder_issue('/mnt/sda1', ['/']), { path: 'not-allowed' }, 'never the whole file system');
	eq(S.folder_names(['b', '.x', 'a', 'f', 7], (e) => e != 'f'), ['a', 'b']);
});

done();
