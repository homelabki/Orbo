// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// install space (#251): /usr/libexec/orbo-space, the job useDrive and useFlash start: the commands
// it runs in order, the fstab it writes, its job file, and the clean-up when a step fails.

'use strict';

import { test, eq, ok, done } from 't';

const LEB = 126976, MiB = 1024 * 1024;

global.ORBO_SPACE_TEST = true;
global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	for (let k, rc in F.fail ?? {})
		if (index(cmd, k) >= 0)
			return rc;

	// ubimkvol makes the volume (sysfs).
	if (index(cmd, '/usr/sbin/ubimkvol ') == 0) {
		push(F.listings['/sys/class/ubi'], 'ubi0_3');
		F.files['/sys/class/ubi/ubi0_3/name'] = 'orbo_extra';
		F.files['/sys/class/ubi/ubi0_3/reserved_ebs'] = '100';
	}

	return 0;
};

function router() {
	const F = {
		wall: 1795350000,
		files: {
			'/proc/mounts': '/dev/root /rom squashfs ro 0 0\n/dev/ubi0_2 /overlay ubifs rw 0 0\n/dev/sda1 /mnt/sda1 vfat rw 0 0\n',
			'/proc/sys/kernel/random/boot_id': 'B1\n',
			'/sys/class/ubi/ubi0/eraseblock_size': `${LEB}`,
			'/sys/class/ubi/ubi0/total_eraseblocks': '2000',
			'/sys/class/ubi/ubi0/avail_eraseblocks': '1500',
			'/sys/class/ubi/ubi0/mtd_num': '3',
			'/sys/class/ubi/ubi0_2/name': 'rootfs_data',
			'/sys/class/ubi/ubi0_2/reserved_ebs': '300',
		},
		exec: { '/usr/sbin/mkfs.ext4': true, '/usr/sbin/ubimkvol': true, '/usr/sbin/ubirmvol': true, '/sbin/block': true },
		listings: { '/sys/class/ubi': ['ubi0', 'ubi0_2'] },
		system: [],
		uciconf: { fstab: { cfg01: { '.type': 'global', '.name': 'cfg01' } } },
	};

	F.popen = (cmd) => {
		if (cmd == "/sbin/block info '/dev/sda1' 2>/dev/null")
			return { out: '/dev/sda1: UUID="e1-e2" LABEL="orbo-extroot" TYPE="ext4"\n', rc: 0 };

		if (cmd == '/sbin/block info 2>/dev/null')
			return { out: '/dev/ubi0_2: UUID="RD" TYPE="ubifs"\n' + (F.no_ubi_uuid ? '' : '/dev/ubi0_3: UUID="u3" TYPE="ubifs"\n'), rc: 0 };

		return null;
	};

	return F;
}

const here = sourcepath(0, true);
global.FAKE = router();
const runner = loadfile(here + '/../../libexec/orbo-space')();
const job = () => json(global.FAKE.files['/tmp/orbo/space/job.json']);
const MNT = "'/tmp/orbo/space/mnt'";

test('drive: unmount, format, fstab, copy', () => {
	global.FAKE = router();
	eq(runner.drive('/dev/sda1'), 0);
	eq(global.FAKE.system, [
		"umount '/mnt/sda1' </dev/null >/dev/null 2>&1",
		"/usr/sbin/mkfs.ext4 -F -q -E nodiscard -L orbo-extroot '/dev/sda1' </dev/null >/dev/null 2>&1",
		`mount -t ext4 '/dev/sda1' ${MNT} </dev/null >/dev/null 2>&1`,
		`tar -C /overlay -cf - . | tar -C ${MNT} -xf - </dev/null >/dev/null 2>&1`,
		'sync </dev/null >/dev/null 2>&1',
		`umount ${MNT} </dev/null >/dev/null 2>&1`,
	]);
	eq(global.FAKE.uciconf.fstab.orbo_extroot, {
		'.type': 'mount', uuid: 'e1-e2', target: '/overlay', enabled: '1', orbo_kind: 'drive', orbo_device: '/dev/sda1', orbo_boot: 'B1',
	});
	eq(global.FAKE.uciconf.fstab.orbo_rwm, { '.type': 'mount', device: '/dev/ubi0_2', target: '/rwm', enabled: '1' });
	eq(global.FAKE.commits, ['fstab']);
	const j = job();
	eq([j.kind, j.device, j.state, j.step], ['drive', '/dev/sda1', 'done', 'done']);
});

test('drive: a failed step stops; a failed copy disables the fstab again', () => {
	global.FAKE = router();
	global.FAKE.fail = { "umount '/mnt/sda1'": 1 };
	eq(runner.drive('/dev/sda1'), 1);
	eq([job().state, job().error], ['failed', 'in-use']);
	eq(length(global.FAKE.system), 1, 'nothing formatted');

	global.FAKE = router();
	global.FAKE.fail = { 'mkfs.ext4': 1 };
	eq(runner.drive('/dev/sda1'), 1);
	eq(job().error, 'format');
	eq(global.FAKE.uciconf.fstab.orbo_extroot, null);

	global.FAKE = router();
	global.FAKE.fail = { 'tar -C': 1 };
	eq(runner.drive('/dev/sda1'), 1);
	eq(job().error, 'copy');
	eq(global.FAKE.uciconf.fstab.orbo_extroot.enabled, '0');
	eq(global.FAKE.uciconf.fstab.orbo_rwm.enabled, '0');
	ok(`umount ${MNT} </dev/null >/dev/null 2>&1` in global.FAKE.system);

	global.FAKE = router();
	eq(runner.drive('/dev/ubi0_2'), 1);
	eq(job().error, 'bad-device');
	eq(runner.drive('/dev/mtdblock3'), 1);
	global.FAKE.files['/proc/mounts'] += '/dev/sdb1 /boot ext4 rw 0 0\n';
	eq(runner.drive('/dev/sdb2'), 1, 'a partition of the boot disk');
	eq(job().error, 'bad-device');
	eq(global.FAKE.system, []);
});

test('flash: new volume, first mount formats it, fstab, copy', () => {
	global.FAKE = router();
	const size = 300 * LEB;
	eq(runner.flash('ubi0', `${size}`, '0'), 0);
	eq(global.FAKE.system, [
		`/usr/sbin/ubimkvol /dev/ubi0 -N orbo_extra -s ${size} </dev/null >/dev/null 2>&1`,
		`mount -t ubifs ubi0:orbo_extra ${MNT} </dev/null >/dev/null 2>&1`,
		`tar -C /overlay -cf - . | tar -C ${MNT} -xf - </dev/null >/dev/null 2>&1`,
		'sync </dev/null >/dev/null 2>&1',
		`umount ${MNT} </dev/null >/dev/null 2>&1`,
	]);
	eq(global.FAKE.uciconf.fstab.orbo_extroot.uuid, 'u3');
	eq(global.FAKE.uciconf.fstab.orbo_extroot.orbo_kind, 'flash');
	eq(global.FAKE.uciconf.fstab.orbo_extroot.orbo_device, 'ubi0:orbo_extra');
	eq([job().state, job().size], ['done', size]);
});

test('flash: no UBIFS extroot support removes the volume again; bad arguments do nothing', () => {
	global.FAKE = router();
	global.FAKE.no_ubi_uuid = true;
	eq(runner.flash('ubi0', `${300 * LEB}`, '0'), 1);
	eq(job().error, 'no-ubifs-extroot');
	eq(slice(global.FAKE.system, -2), [`umount ${MNT} </dev/null >/dev/null 2>&1`, '/usr/sbin/ubirmvol /dev/ubi0 -N orbo_extra </dev/null >/dev/null 2>&1']);
	eq(global.FAKE.uciconf.fstab.orbo_extroot, null);

	global.FAKE = router();
	eq(runner.flash('ubi0;reboot', '1', '0'), 1);
	eq(runner.flash('ubi0', '1024', '0'), 1, 'below the minimum');
	eq(runner.flash('ubi0', '1e9', '0'), 1);
	eq(global.FAKE.system, []);
});

done();
