// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// install space (#251): /proc/mtd and /sys/class/ubi parsing, partition roles, the extroot state
// and the flash plan against fixture outputs of real layouts (Qualcomm NAND with a backup firmware
// slot, NAND with free LEBs, NOR with JFFS2, x86 without MTD, an unknown UBI volume).

'use strict';

import { test, eq, ok, done } from 't';
import * as S from 'orbo.storage';
import * as X from 'orbo.space';

const MiB = 1024 * 1024;

// A Qualcomm IPQ NAND router (Netgear-style): one firmware slot used, the second one left alone.
const MTD_QCA = `dev:    size   erasesize  name
mtd0: 00100000 00020000 "0:SBL1"
mtd1: 00100000 00020000 "0:MIBIB"
mtd2: 00300000 00020000 "0:QSEE"
mtd3: 00080000 00020000 "0:DEVCFG"
mtd4: 00080000 00020000 "0:RPM"
mtd5: 00080000 00020000 "0:CDT"
mtd6: 00080000 00020000 "0:APPSBLENV"
mtd7: 00100000 00020000 "0:APPSBL"
mtd8: 00080000 00020000 "0:ART"
mtd9: 04000000 00020000 "rootfs"
mtd10: 04000000 00020000 "rootfs_1"
mtd11: 00080000 00020000 "0:ETHPHYFW"
mtd12: 00800000 00020000 "reserved"
`;

/** A /sys/class/ubi tree: { device: { mtd, leb, total, avail, vols: [[id, name, lebs]] } }. */
function sysfs(devs) {
	const files = {}, names = ['ubi_ctrl', 'version'];

	for (let d, x in devs) {
		push(names, d);
		files[`/sys/class/ubi/${d}/eraseblock_size`] = `${x.leb}\n`;
		files[`/sys/class/ubi/${d}/total_eraseblocks`] = `${x.total}\n`;
		files[`/sys/class/ubi/${d}/avail_eraseblocks`] = `${x.avail}\n`;
		files[`/sys/class/ubi/${d}/mtd_num`] = `${x.mtd}\n`;

		for (let v in x.vols) {
			push(names, `${d}_${v[0]}`);
			files[`/sys/class/ubi/${d}_${v[0]}/name`] = `${v[1]}\n`;
			files[`/sys/class/ubi/${d}_${v[0]}/reserved_ebs`] = `${v[2]}\n`;
			files[`/sys/class/ubi/${d}_${v[0]}/usable_eb_size`] = `${x.leb}\n`;
		}
	}

	return { rf: (p) => files[p], ls: (p) => p == '/sys/class/ubi' ? names : null };
}

const LEB = 126976;

const MOUNTS_UBI = S.parse_mounts(`/dev/root /rom squashfs ro,relatime 0 0
overlayfs:/overlay / overlay rw,noatime,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work 0 0
/dev/ubi0_2 /overlay ubifs rw,noatime,assert=read-only,ubi=0,vol=2 0 0
tmpfs /tmp tmpfs rw,nosuid,nodev,noatime 0 0
`);

const DF_UBI = S.parse_df(`Filesystem           1024-blocks    Used Available Capacity Mounted on
/dev/root                 6912      6912         0 100% /rom
/dev/ubi0_2              38628     17836     20792  46% /overlay
overlayfs:/overlay       38628     17836     20792  46% /
`);

test('parse_mtd and partition roles', () => {
	const p = X.parse_mtd(MTD_QCA);
	eq(length(p), 13);
	eq(p[0], { index: 0, name: '0:SBL1', size: MiB, erasesize: 131072 });
	eq(p[9], { index: 9, name: 'rootfs', size: 64 * MiB, erasesize: 131072 });
	eq(map(p, (x) => X.mtd_role(x.name)), [
		'boot', 'boot', 'boot', 'boot', 'boot', 'boot', 'boot', 'boot', 'calibration',
		'firmware', 'backup', 'calibration', 'vendor',
	]);
	eq(map(['u-boot', 'u-boot-env', 'factory', 'Factory', 'firmware', 'kernel2', 'ubi_1', 'mystery', 'ntgrdata', 'Config'], X.mtd_role),
		['boot', 'boot', 'calibration', 'calibration', 'firmware', 'backup', 'backup', 'unknown', 'vendor', 'vendor']);
	eq(X.parse_mtd(''), []);
	eq(X.parse_mtd(null), []);
});

test('read_ubi: devices and volumes from sysfs', () => {
	const f = sysfs({ ubi0: { mtd: 9, leb: LEB, total: 492, avail: 0, vols: [[1, 'rootfs', 60], [0, 'kernel', 40], [2, 'rootfs_data', 384]] } });
	eq(X.read_ubi(f.rf, f.ls), [{
		device: 'ubi0', mtd: 9, leb_size: LEB, size: 492 * LEB, free: 0, free_lebs: 0,
		volumes: [
			{ id: 0, name: 'kernel', size: 40 * LEB, lebs: 40 },
			{ id: 1, name: 'rootfs', size: 60 * LEB, lebs: 60 },
			{ id: 2, name: 'rootfs_data', size: 384 * LEB, lebs: 384 },
		],
	}]);
	eq(X.read_ubi(() => null, () => null), [], 'no UBI at all');
});

test('ubi_ref spellings', () => {
	eq(X.ubi_ref('/dev/ubi0_2'), { ubi: 'ubi0', id: 2 });
	eq(X.ubi_ref('ubi1:rootfs_data'), { ubi: 'ubi1', name: 'rootfs_data' });
	eq(X.ubi_ref('ubiblock0_1'), { ubi: 'ubi0', id: 1 });
	eq(X.ubi_ref('/dev/sda1'), null);
});

const OFF = { state: 'off' };

test('Qualcomm NAND, rootfs_data took every LEB: information only, backup slot left alone', () => {
	const f = sysfs({ ubi0: { mtd: 9, leb: LEB, total: 492, avail: 0, vols: [[0, 'kernel', 40], [1, 'rootfs', 60], [2, 'rootfs_data', 384]] } });
	const plan = X.flash_plan({
		parts: X.parse_mtd(MTD_QCA), ubi: X.read_ubi(f.rf, f.ls), mounts: MOUNTS_UBI,
		overlay: X.overlay_of(MOUNTS_UBI, DF_UBI), ubiblocks: ['ubiblock0_1'], ubi_magic: { '10': true, '12': false },
		extroot: OFF, block_ubi: true,
	});
	eq(plan.verdict, 'info');
	eq(plan.offer, null);
	eq(plan.notes, ['backup-firmware', 'ubi-full']);
	eq(plan.parts[9], { index: 9, name: 'rootfs', size: 64 * MiB, role: 'firmware', ubi: 'ubi0', in_use: true });
	eq(plan.parts[10], { index: 10, name: 'rootfs_1', size: 64 * MiB, role: 'backup', ubi_image: true, in_use: false });
	eq(plan.parts[0].in_use, true, 'boot loader');
	eq(plan.parts[8].in_use, true, 'ART');
	eq(plan.parts[12], { index: 12, name: 'reserved', size: 8 * MiB, role: 'vendor', in_use: false });
	eq(plan.ubi[0].overlay, true);
	eq(map(plan.ubi[0].volumes, (v) => [v.name, v.role, v.in_use]), [['kernel', 'system', true], ['rootfs', 'system', true], ['rootfs_data', 'system', true]]);
});

test('NAND with free LEBs: a new volume, minus the firmware reserve', () => {
	// 256 MiB of LEBs; kernel 6 MiB, rootfs 20 MiB, rootfs_data 32 MiB, the rest free.
	const per = (m) => int(m * MiB / LEB);
	const total = per(256), used = per(6) + per(20) + per(32);
	const f = sysfs({ ubi0: { mtd: 3, leb: LEB, total, avail: total - used, vols: [[0, 'kernel', per(6)], [1, 'rootfs', per(20)], [2, 'rootfs_data', per(32)]] } });
	const overlay = { device: '/dev/ubi0_2', fs: 'ubifs', size: 30 * MiB, free: 12 * MiB };
	const c = {
		parts: X.parse_mtd('mtd3: 10000000 00020000 "ubi"\n'), ubi: X.read_ubi(f.rf, f.ls), mounts: MOUNTS_UBI,
		overlay, ubiblocks: ['ubiblock0_1'], ubi_magic: {}, extroot: OFF, block_ubi: true,
	};
	let plan = X.flash_plan(c);
	const free = (total - used) * LEB;
	const lebs = int((free - X.RESERVE) / LEB);
	eq(plan.verdict, 'action');
	eq(plan.notes, []);
	eq(plan.offer, { ubi: 'ubi0', size: lebs * LEB, reuse: false });
	ok(plan.offer.size <= free - 32 * MiB, 'keeps 32 MiB free');

	// A bigger firmware: the reserve is the kernel and rootfs size.
	const f2 = sysfs({ ubi0: { mtd: 3, leb: LEB, total, avail: total - per(6) - per(60) - per(32), vols: [[0, 'kernel', per(6)], [1, 'rootfs', per(60)], [2, 'rootfs_data', per(32)]] } });
	plan = X.flash_plan({ ...c, ubi: X.read_ubi(f2.rf, f2.ls) });
	eq(plan.offer.size, int(((total - per(6) - per(60) - per(32)) * LEB - (per(6) + per(60)) * LEB) / LEB) * LEB);

	// Without UBIFS extroot in fstools (block info lists no UBI volume): nothing offered.
	plan = X.flash_plan({ ...c, block_ubi: false });
	eq([plan.verdict, plan.offer, plan.notes], ['none', null, ['no-ubifs-extroot']]);

	// Not enough to beat the overlay by 16 MiB.
	plan = X.flash_plan({ ...c, overlay: { ...overlay, size: 200 * MiB } });
	eq([plan.verdict, plan.notes], ['none', ['ubi-small']]);

	// Already moved (extroot on): nothing more.
	plan = X.flash_plan({ ...c, extroot: { state: 'active' } });
	eq([plan.verdict, plan.offer, plan.notes], ['none', null, ['extroot']]);
});

test('Orbo\'s own unused volume is counted back in (reuse)', () => {
	const per = (m) => int(m * MiB / LEB);
	const total = per(256);
	const vols = [[0, 'kernel', per(6)], [1, 'rootfs', per(20)], [2, 'rootfs_data', per(32)], [3, 'orbo_extra', per(100)]];
	const f = sysfs({ ubi0: { mtd: 3, leb: LEB, total, avail: total - per(158), vols } });
	const plan = X.flash_plan({
		parts: [], ubi: X.read_ubi(f.rf, f.ls), mounts: MOUNTS_UBI, ubiblocks: [],
		overlay: { device: '/dev/ubi0_2', fs: 'ubifs', size: 30 * MiB, free: 1 }, extroot: OFF, block_ubi: true,
	});
	eq(plan.offer.reuse, true);
	eq(plan.offer.size, int(((total - per(158)) * LEB + per(100) * LEB - X.RESERVE) / LEB) * LEB);
	eq(plan.ubi[0].volumes[3], { id: 3, name: 'orbo_extra', size: per(100) * LEB, role: 'orbo', in_use: false });
});

test('an unknown UBI volume is shown, never offered', () => {
	const f = sysfs({ ubi0: { mtd: 9, leb: LEB, total: 492, avail: 2, vols: [[0, 'kernel', 40], [1, 'rootfs', 60], [2, 'rootfs_data', 300], [3, 'vendor_cfg', 88]] } });
	const plan = X.flash_plan({
		parts: X.parse_mtd(MTD_QCA), ubi: X.read_ubi(f.rf, f.ls), mounts: MOUNTS_UBI, ubiblocks: ['ubiblock0_1'],
		overlay: X.overlay_of(MOUNTS_UBI, DF_UBI), ubi_magic: {}, extroot: OFF, block_ubi: true,
	});
	eq(plan.verdict, 'info');
	eq(plan.notes, ['unknown-volume', 'backup-firmware', 'ubi-full']);
	eq(plan.ubi[0].volumes[3], { id: 3, name: 'vendor_cfg', size: 88 * LEB, role: 'unknown', in_use: false });
});

test('NOR flash with JFFS2, x86 without MTD, no overlay', () => {
	const mounts = S.parse_mounts('/dev/root /rom squashfs ro 0 0\n/dev/mtdblock5 /overlay jffs2 rw,noatime 0 0\n');
	let plan = X.flash_plan({
		parts: X.parse_mtd('mtd0: 00040000 00010000 "u-boot"\nmtd1: 00010000 00010000 "art"\nmtd2: 00fa0000 00010000 "firmware"\nmtd3: 00200000 00010000 "kernel"\nmtd4: 00da0000 00010000 "rootfs"\nmtd5: 00800000 00010000 "rootfs_data"\n'),
		ubi: [], mounts, overlay: { device: '/dev/mtdblock5', fs: 'jffs2', size: 8 * MiB, free: 3 * MiB }, ubiblocks: [], ubi_magic: {}, extroot: OFF,
	});
	eq([plan.verdict, plan.notes, plan.offer], ['none', ['nor'], null]);
	eq(plan.parts[5].in_use, true, 'mounted mtdblock');

	plan = X.flash_plan({ parts: [], ubi: [], mounts: [], overlay: { device: '/dev/loop0', fs: 'f2fs', size: 100 * MiB, free: 90 * MiB }, extroot: OFF });
	eq([plan.verdict, plan.notes], ['none', ['no-mtd']]);

	plan = X.flash_plan({ parts: [], ubi: [], mounts: [], overlay: null, extroot: OFF });
	eq([plan.verdict, plan.notes], ['none', ['no-overlay']]);
});

test('extroot state from fstab', () => {
	const orbo = (o) => ({ '.type': 'mount', '.name': 'orbo_extroot', uuid: 'U1', target: '/overlay', orbo_kind: 'drive', orbo_device: '/dev/sda1', orbo_boot: 'B1', ...o });
	const secs = (o) => X.extroot_sections([{ '.type': 'global', '.name': 'cfg01' }, orbo(o)]);

	eq(X.extroot_state(X.extroot_sections([]), null, 'B1'), { state: 'off' });
	eq(X.extroot_state(secs({}), null, 'B1'), { state: 'pending', kind: 'drive', device: '/dev/sda1', uuid: 'U1' });
	eq(X.extroot_state(secs({}), 'U1', 'B2').state, 'active');
	eq(X.extroot_state(secs({}), null, 'B2').state, 'missing', 'set up before this boot, not used');
	eq(X.extroot_state(secs({ enabled: '0' }), 'U1', 'B2').state, 'stopping');
	eq(X.extroot_state(secs({ enabled: '0' }), null, 'B2'), { state: 'off' });
	eq(X.extroot_state(secs({ orbo_kind: 'flash', orbo_device: 'ubi0:orbo_extra' }), 'U1', 'B2'),
		{ state: 'active', kind: 'flash', device: 'ubi0:orbo_extra', uuid: 'U1' });

	const hand = X.extroot_sections([{ '.type': 'mount', '.name': 'extroot', uuid: 'H', target: '/overlay' }]);
	eq(X.extroot_state(hand, 'H', 'B1'), { state: 'manual' });
	eq(X.extroot_state(X.extroot_sections([{ '.type': 'mount', '.name': 'extroot', target: '/overlay', enabled: '0' }]), null, 'B'), { state: 'off' });
});

test('drive checks, block info helpers, stale jobs', () => {
	const ov = { device: '/dev/ubi0_2', size: 38 * MiB };
	eq(X.drive_issue({ device: '/dev/sda1', size: 8 * 1024 * MiB }, ov), null);
	eq(X.drive_issue({ device: '/dev/sda1', size: 32 * MiB }, ov), 'too-small');
	eq(X.drive_issue({ device: '/dev/sda1', size: 64 * MiB }, { device: '/dev/x', size: 100 * MiB }), 'too-small');
	eq(X.drive_issue({ device: '/dev/sda1', size: 1 << 34 }, { device: '/dev/sda1', size: 1 }), 'is-overlay');

	const info = S.parse_block_info('/dev/ubi0_2: UUID="ab-cd" VERSION="w5r0/a5" MOUNT="/overlay" TYPE="ubifs"\n/dev/sda1: UUID="1234" LABEL="x" TYPE="ext4"\n/dev/mtdblock3: TYPE="squashfs"\n');
	eq(X.uuid_of(info, '/dev/sda1'), '1234');
	eq(X.uuid_of(info, '/dev/mtdblock3'), null);
	eq(X.block_lists_ubi(info), true);
	eq(X.block_lists_ubi(S.parse_block_info('/dev/sda1: UUID="1" TYPE="ext4"\n')), false);

	eq(X.job_view(null, 100), null);
	eq(X.job_view({ state: 'running', at: 100 }, 200), { state: 'running', at: 100 });
	eq(X.job_view({ state: 'running', at: 100 }, 100 + X.STALE + 1), { state: 'failed', at: 100, error: 'stale' });
	eq(X.job_view({ state: 'done', at: 1 }, 1e9).state, 'done');
});

done();
