// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// install space (#251): the `space`, `useDrive`, `useFlash`, `stopExtra` and `removeVolume`
// methods of router/ucode/orbo-storage.uc against a fake NAND router with a USB drive.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const MiB = 1024 * 1024, LEB = 126976;
const per = (m) => int(m * MiB / LEB);

/** A NAND router: ubi0 on mtd3 ("ubi", 256 MiB) with `avail` free LEBs, a USB drive sda1. */
function router(o) {
	o ??= {};
	const total = per(256);
	const vols = [[0, 'kernel', per(6)], [1, 'rootfs', per(20)], [2, 'rootfs_data', per(32)], ...(o.vols ?? [])];
	let used = 0;

	for (let v in vols)
		used += v[2];

	const F = {
		wall: 1795350000,
		files: {
			'/proc/partitions': 'major minor #blocks name\n\n 31 0 512 mtdblock0\n 8 0 7814037 sda\n 8 1 7813120 sda1\n',
			'/proc/mounts': '/dev/root /rom squashfs ro 0 0\n/dev/ubi0_2 /overlay ubifs rw,noatime 0 0\noverlayfs:/overlay / overlay rw 0 0\n/dev/sda1 /mnt/sda1 vfat rw 0 0\n' + (o.mounts ?? ''),
			'/proc/cmdline': 'console=ttyMSM0',
			'/proc/mtd': 'dev:    size   erasesize  name\nmtd0: 00100000 00020000 "0:SBL1"\nmtd1: 00080000 00020000 "0:ART"\nmtd2: 00800000 00020000 "firmware_1"\nmtd3: 10000000 00020000 "ubi"\n',
			'/proc/sys/kernel/random/boot_id': 'B1\n',
			'/dev/mtd2': 'UBI#\x01\x00\x00\x00',
			'/sys/class/ubi/ubi0/eraseblock_size': `${LEB}`,
			'/sys/class/ubi/ubi0/total_eraseblocks': `${total}`,
			'/sys/class/ubi/ubi0/avail_eraseblocks': `${o.avail ?? total - used}`,
			'/sys/class/ubi/ubi0/mtd_num': '3',
		},
		exec: { '/usr/sbin/ubimkvol': true, '/usr/sbin/ubirmvol': true },
		links: { '/sys/block/sda': '../devices/platform/usb1/1-1/host0/block/sda' },
		system: [],
		listings: {
			'/proc': ['1'],
			'/sys/class/ubi': ['ubi0', 'ubi_ctrl'],
			'/sys/class/block': ['mtdblock0', 'ubiblock0_1', 'sda', 'sda1'],
		},
		uciconf: { fstab: { cfg01: { '.type': 'global', '.name': 'cfg01', anon_mount: '1' } }, ...(o.uci ?? {}) },
	};

	for (let v in vols) {
		push(F.listings['/sys/class/ubi'], `ubi0_${v[0]}`);
		F.files[`/sys/class/ubi/ubi0_${v[0]}/name`] = v[1];
		F.files[`/sys/class/ubi/ubi0_${v[0]}/reserved_ebs`] = `${v[2]}`;
		F.files[`/sys/class/ubi/ubi0_${v[0]}/usable_eb_size`] = `${LEB}`;
	}

	if (o.block !== false)
		F.exec['/sbin/block'] = true;

	if (o.mkfs !== false)
		F.exec['/usr/sbin/mkfs.ext4'] = true;

	F.block = o.blockinfo ?? '/dev/ubi0_2: UUID="RD" VERSION="w5r0/a5" MOUNT="/overlay" TYPE="ubifs"\n/dev/sda1: UUID="6A3F-1C22" LABEL="Stick" VERSION="FAT32" TYPE="vfat"\n';
	F.popen = (cmd) => {
		if (cmd == '/sbin/block info 2>/dev/null')
			return { out: F.block, rc: 0 };

		if (cmd == 'df -kP /overlay 2>/dev/null')
			return { out: 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/ubi0_2 30720 10240 20480 34% /overlay\n', rc: 0 };

		if (cmd == 'df -kP 2>/dev/null')
			return { out: 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 7811072 1024 7810048 1% /mnt/sda1\n', rc: 0 };

		return null;
	};

	return F;
}

global.system = (cmd) => {
	push(global.FAKE.system, cmd);
	return global.FAKE.rc?.[cmd] ?? 0;
};

const here = sourcepath(0, true);
global.FAKE = router();
const api = loadfile(here + '/../../ucode/orbo-storage.uc')()['orbo.storage'];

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

const offer_size = (avail) => int((avail * LEB - 32 * MiB) / LEB) * LEB;

test('space: overlay, flash report with an offer, extroot off', () => {
	global.FAKE = router();
	const r = call('space');
	eq(r.code, 0);
	const s = r.data;
	eq(s.overlay, { device: '/dev/ubi0_2', fs: 'ubifs', size: 30720 * 1024, free: 20480 * 1024, extroot: false });
	eq(s.extroot, { state: 'off', revertable: false });
	eq(s.job, null);
	eq(s.flash.verdict, 'action');
	const avail = per(256) - per(6) - per(20) - per(32);
	eq(s.flash.offer, { ubi: 'ubi0', size: offer_size(avail), reuse: false });
	eq(s.flash.notes, ['backup-firmware']);
	eq(s.flash.parts[2], { index: 2, name: 'firmware_1', size: 8 * MiB, role: 'backup', ubi_image: true, in_use: false });
	eq(s.flash.needs, null);
});

test('space: tools missing, no overlay', () => {
	global.FAKE = router({ block: false, mkfs: false });
	let s = call('space').data;
	eq(s.extroot.blocked, 'no-block');
	eq(s.flash.needs, 'ubi');
	eq(s.flash.verdict, 'action', 'without block-mount the offer still shows, with the package to install');

	global.FAKE = router({ mkfs: false });
	eq(call('space').data.extroot.blocked, 'no-mkfs');

	global.FAKE = router({ blockinfo: '/dev/sda1: UUID="1" TYPE="vfat"\n' });
	s = call('space').data;
	eq([s.flash.verdict, s.flash.notes], ['info', ['backup-firmware', 'no-ubifs-extroot']]);

	global.FAKE = router();
	global.FAKE.files['/proc/mounts'] = '/dev/vda2 / ext4 rw 0 0\n';
	s = call('space').data;
	eq([s.overlay, s.extroot.blocked, s.flash.notes], [null, 'no-overlay', ['other-ubi', 'backup-firmware', 'no-overlay']]);
});

test('useDrive: checks, then the job starts detached', () => {
	global.FAKE = router();
	eq(call('useDrive', { device: '/dev/sda1' }).data.error.fields, { confirm: 'required' });
	eq(call('useDrive', { device: '/dev/sda1;reboot', confirm: '/dev/sda1;reboot' }).data.error.fields, { device: 'bad-value' });
	eq(call('useDrive', { device: '/dev/ubi0_2', confirm: '/dev/ubi0_2' }).data.error.fields, { device: 'bad-value' });
	eq(call('useDrive', { device: '/dev/sdb1', confirm: '/dev/sdb1' }), { code: 4, data: { error: { kind: 'not-found', message: '/dev/sdb1 is not a drive', fields: { device: 'not-found' } } } });
	eq(global.FAKE.system, [], 'nothing ran');

	global.FAKE = router({ mkfs: false });
	eq(call('useDrive', { device: '/dev/sda1', confirm: '/dev/sda1' }).data.error, { kind: 'not-found', message: 'mkfs.ext4 is not installed', fields: { package: 'e2fsprogs' } });

	global.FAKE = router();
	const r = call('useDrive', { device: '/dev/sda1', confirm: '/dev/sda1' });
	eq(r.code, 0);
	eq(global.FAKE.system, ["/usr/libexec/orbo-space 'drive' '/dev/sda1' </dev/null >/dev/null 2>&1 &"]);
	eq(r.data.job, { kind: 'drive', device: '/dev/sda1', state: 'running', step: 'prepare', at: global.FAKE.files['/tmp/orbo/space/job.json'] ? json(global.FAKE.files['/tmp/orbo/space/job.json']).at : null });
	eq(call('useDrive', { device: '/dev/sda1', confirm: '/dev/sda1' }).data.error.fields, { job: 'running' }, 'one job at a time');
});

test('useDrive: refused while extroot is set up or apk runs', () => {
	global.FAKE = router({ uci: { fstab: { orbo_extroot: { '.type': 'mount', '.name': 'orbo_extroot', uuid: 'X', target: '/overlay', orbo_boot: 'B1' } } } });
	eq(call('useDrive', { device: '/dev/sda1', confirm: '/dev/sda1' }).data.error.fields, { extroot: 'pending' });

	global.FAKE = router();
	push(global.FAKE.listings['/proc'], '77');
	global.FAKE.links['/proc/77/exe'] = '/usr/bin/apk';
	eq(call('useDrive', { device: '/dev/sda1', confirm: '/dev/sda1' }).data.error.fields, { job: 'apk' });
});

test('useFlash: the size must match the offer', () => {
	global.FAKE = router();
	const size = call('space').data.flash.offer.size;
	eq(call('useFlash', { size: size - LEB }).data.error.fields, { size: 'changed' });
	eq(call('useFlash', { size }).code, 0);
	eq(global.FAKE.system, [`/usr/libexec/orbo-space 'flash' 'ubi0' '${size}' '0' </dev/null >/dev/null 2>&1 &`]);

	global.FAKE = router({ avail: 3 });
	eq(call('useFlash', { size }).data.error, { kind: 'conflict', message: 'no unused flash Orbo can use', fields: { flash: 'none' } });

	global.FAKE = router();
	delete global.FAKE.exec['/usr/sbin/ubimkvol'];
	eq(call('useFlash', { size }).data.error.fields, { package: 'ubi-utils' });
});

test('stopExtra: cancel a pending extroot; turn an active one off through /rwm', () => {
	const sec = { '.type': 'mount', '.name': 'orbo_extroot', uuid: '6A3F-1C22', target: '/overlay', orbo_kind: 'drive', orbo_device: '/dev/sda1', orbo_boot: 'B1' };
	global.FAKE = router({ uci: { fstab: { orbo_extroot: { ...sec }, orbo_rwm: { '.type': 'mount', '.name': 'orbo_rwm', device: '/dev/ubi0_2', target: '/rwm' } } } });
	let s = call('space').data;
	eq(s.extroot, { state: 'pending', kind: 'drive', device: '/dev/sda1', uuid: '6A3F-1C22', revertable: true });
	eq(s.flash.notes, ['backup-firmware', 'extroot']);
	s = call('stopExtra').data;
	eq(s.extroot.state, 'off');
	eq(global.FAKE.uciconf.fstab.orbo_extroot.enabled, '0');
	eq(global.FAKE.uciconf.fstab.orbo_rwm.enabled, '0');
	eq(call('stopExtra').data.error.fields, { extroot: 'off' });

	// Active: the overlay is the drive, the flash overlay at /rwm.
	global.FAKE = router({
		uci: { fstab: { orbo_extroot: { ...sec, orbo_boot: 'B0' } } },
		blockinfo: '/dev/sda1: UUID="6A3F-1C22" LABEL="orbo-extroot" TYPE="ext4"\n/dev/ubi0_2: UUID="RD" TYPE="ubifs"\n',
	});
	global.FAKE.files['/proc/mounts'] = '/dev/root /rom squashfs ro 0 0\n/dev/sda1 /overlay ext4 rw 0 0\n/dev/ubi0_2 /rwm ubifs rw 0 0\n';
	s = call('space').data;
	eq([s.extroot.state, s.extroot.revertable, s.overlay.extroot], ['active', false, true], 'no /rwm fstab: not revertable');
	global.FAKE.files['/rwm/upper/etc/config/fstab'] = 'config mount orbo_extroot\n';
	s = call('space').data;
	eq(s.extroot.revertable, true);
	s = call('stopExtra').data;
	eq(global.FAKE.system, ['uci -q -c /rwm/upper/etc/config set fstab.orbo_extroot.enabled=0 && { uci -q -c /rwm/upper/etc/config set fstab.orbo_rwm.enabled=0; uci -q -c /rwm/upper/etc/config commit fstab; }']);
	eq([s.extroot.state, s.extroot.revertable], ['stopping', false]);

	// Set up before this boot, drive not found: missing, can be turned off.
	global.FAKE = router({ uci: { fstab: { orbo_extroot: { ...sec, orbo_boot: 'B0' } } }, blockinfo: '/dev/ubi0_2: UUID="RD" TYPE="ubifs"\n' });
	eq(call('space').data.extroot.state, 'missing');
});

test('removeVolume: only Orbo\'s own unused volume', () => {
	global.FAKE = router();
	eq(call('removeVolume').data.error.fields, { volume: 'not-found' });

	global.FAKE = router({ vols: [[3, 'orbo_extra', per(100)]] });
	const s = call('space').data;
	eq(s.flash.offer.reuse, true);
	eq(call('removeVolume').code, 0);
	eq(global.FAKE.system, ['/usr/sbin/ubirmvol /dev/ubi0 -N orbo_extra >/dev/null 2>&1']);

	global.FAKE = router({ vols: [[3, 'orbo_extra', per(100)]], mounts: '/dev/ubi0_3 /tmp/x ubifs rw 0 0\n' });
	eq(call('removeVolume').data.error.fields, { volume: 'not-found' }, 'mounted: in use');
});

done();
