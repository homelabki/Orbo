// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// install space (#251): pure helpers for the `space` methods of router/ucode/orbo-storage.uc and
// for /usr/libexec/orbo-space, unit-tested on the host with fixture outputs.
//
// Two ways to get more room for packages (the overlay, where apk writes):
// - extroot on a drive (USB/SATA): format it ext4, copy the overlay, fstab `orbo_extroot`
//   (target /overlay) and `orbo_rwm` (the flash overlay at /rwm, to turn it off again), reboot;
// - unused flash: read-only detection from /proc/mtd and /sys/class/ubi. The one action ever
//   offered is a new UBI volume `orbo_extra` made of free LEBs of the UBI device that holds the
//   overlay, used as extroot the same way, and only when it is clearly bigger than the overlay and
//   leaves room for future firmware upgrades. MTD partitions (boot loader, calibration, firmware,
//   backup firmware, vendor data) and UBI volumes Orbo did not make are shown, never touched.

'use strict';

const MiB = 1024 * 1024;

/** The UBI volume Orbo makes. */
const VOLUME = 'orbo_extra';
/** fstab sections Orbo writes. */
const SEC_EXTROOT = 'orbo_extroot';
const SEC_RWM = 'orbo_rwm';
/** A new volume must be at least this big… */
const MIN_VOLUME = 32 * MiB;
/** …and bigger than the overlay it replaces by this much. */
const MIN_GAIN = 16 * MiB;
/** Free LEBs always left for firmware upgrades (sysupgrade recreates kernel and rootfs): at least this, or the size of the kernel and rootfs volumes when bigger. */
const RESERVE = 32 * MiB;
/** A drive must be at least this big. */
const MIN_DRIVE = 64 * MiB;
/** A job that has not written its state for this long is reported as failed. */
const STALE = 15 * 60;

/** `/proc/mtd` → [{ index, name, size, erasesize }]. */
function parse_mtd(text) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^mtd([0-9]+): ([0-9a-fA-F]+) ([0-9a-fA-F]+) "([^"]*)"/);

		if (m)
			push(out, { index: int(m[1]), name: m[4], size: hex(m[2]), erasesize: hex(m[3]) });
	}

	return out;
}

const BOOT = /^(sbl[0-9]*|mibib|qsee|tz|devcfg|rpm|cdt|appsbl|appsblenv|apdp|bootconfig[0-9]*|u-?boot.*|bootloader.*|preloader|bl[0-9]+|fip|hyp|aop|qhee|xbl.*|abl|tme|pmic|cmnlib.*|keymaster|ddr.*|spi|nvram|ubootenv[0-9]*|env|bootenv|boot.*|bbt|gpt|ptable|partition.*|loader|uboot.*|sbi|atf|tfa|devicetree|dtb)$/;
const CAL = /^(art|caldata|factory|eeprom|board_data|bdata|cal(ibration)?|wifi.*|radio|ethphyfw|cfg|mac|macaddr)$/;
const FIRMWARE = /^(firmware|kernel|rootfs|ubi|rootfs_data|linux|ubi_rootfs|os|image|system|rootfs_ubi|ubifs|openwrt)$/;
const BACKUP = /^(firmware|kernel|rootfs|ubi|linux|ubi_rootfs|os|image|system|rootfs_ubi)[_-]?([1-9]|alt|backup|old|b)$/;

/**
 * What an MTD partition is, from its name (`0:` prefixes and case ignored): `boot` (boot loader,
 * its environment, partition tables), `calibration` (ART, Wi-Fi calibration, MAC addresses),
 * `firmware`, `backup` (a second firmware slot: rootfs_1, kernel_1, firmware2…), `vendor` (other
 * known vendor data) or `unknown`.
 */
function mtd_role(name) {
	const n = replace(lc(name ?? ''), /^[0-9]+:/, '');

	if (match(n, BACKUP))
		return 'backup';

	if (match(n, FIRMWARE))
		return 'firmware';

	if (match(n, BOOT))
		return 'boot';

	if (match(n, CAL))
		return 'calibration';

	if (match(n, /^(config|reserved.*|ntgr.*|devinfo|cert.*|crashdump|pot|language|mfg.*|log.*|oops|misc|persist|data|userdata|nvram.*|traffic_meter|board|product.*|hw.*|sn|pin|wps|ntgrdata|ce_.*|backup.*|recovery|rootfs_backup)$/))
		return 'vendor';

	return 'unknown';
}

/** UBI volume names that belong to the system (OpenWrt or the boot loader). */
const UBI_SYSTEM = [
	'kernel', 'rootfs', 'rootfs_data', 'ubootenv', 'ubootenv2', 'ubi_rootfs', 'wifi_fw', 'fip',
	'linux', 'linux2', 'rootfs2', 'kernel2', 'factory', 'art', 'caldata', 'u-boot-env', 'env',
];

/** A volume's role: `system`, `orbo` (Orbo's own `orbo_extra`) or `unknown`. */
function volume_role(name) {
	if (name == VOLUME)
		return 'orbo';

	return index(UBI_SYSTEM, lc(name ?? '')) >= 0 ? 'system' : 'unknown';
}

/**
 * The UBI devices from /sys/class/ubi. `rf(path)` reads a file, `ls(dir)` lists a directory
 * (both null when absent). → [{ device: 'ubi0', mtd, leb_size, size, free, free_lebs,
 * volumes: [{ id, name, size, lebs }] }] sorted by device, volumes by id.
 */
function read_ubi(rf, ls) {
	const root = '/sys/class/ubi';
	const names = sort(filter(ls(root) ?? [], (n) => match(n, /^ubi[0-9]+$/)));
	const all = ls(root) ?? [];
	const num = (p) => {
		const t = trim(rf(p) ?? '');

		return match(t, /^-?[0-9]+$/) ? int(t) : null;
	};
	const out = [];

	for (let d in names) {
		const leb = num(`${root}/${d}/eraseblock_size`);
		const total = num(`${root}/${d}/total_eraseblocks`);
		const avail = num(`${root}/${d}/avail_eraseblocks`);

		if (leb == null || total == null || avail == null)
			continue;

		const vols = [];

		for (let v in all) {
			const m = match(v, regexp(`^${d}_([0-9]+)$`));

			if (!m)
				continue;

			const lebs = num(`${root}/${v}/reserved_ebs`) ?? 0;
			const usable = num(`${root}/${v}/usable_eb_size`) ?? leb;

			push(vols, { id: int(m[1]), name: trim(rf(`${root}/${v}/name`) ?? ''), size: lebs * usable, lebs });
		}

		push(out, {
			device: d,
			mtd: num(`${root}/${d}/mtd_num`),
			leb_size: leb,
			size: total * leb,
			free: avail * leb,
			free_lebs: avail,
			volumes: sort(vols, (a, b) => a.id - b.id),
		});
	}

	return out;
}

/** A UBI volume device as /proc/mounts or fstab spell it → { ubi, id?, name? } or null. */
function ubi_ref(dev) {
	dev = replace(dev ?? '', /^\/dev\//, '');

	let m = match(dev, /^(ubi[0-9]+)_([0-9]+)$/);

	if (m)
		return { ubi: m[1], id: int(m[2]) };

	m = match(dev, /^(ubi[0-9]+):(.+)$/);

	if (m)
		return { ubi: m[1], name: m[2] };

	m = match(dev, /^ubiblock([0-9]+)_([0-9]+)$/);

	if (m)
		return { ubi: `ubi${m[1]}`, id: int(m[2]) };

	return null;
}

/** Whether the `ref` (ubi_ref) names volume `v` of UBI device `u`. */
function ref_is(ref, u, v) {
	return ref != null && ref.ubi == u && (ref.id == v.id || (ref.name != null && ref.name == v.name));
}

/** The overlay from /proc/mounts (storage.parse_mounts) and `df -kP` (storage.parse_df): { device, fs, size, free } or null. */
function overlay_of(mounts, df) {
	let o = null;

	for (let m in mounts)
		if (m.mount == '/overlay')
			o = m;

	if (!o)
		return null;

	const sz = df?.['/overlay'];

	return { device: o.device, fs: o.fs, size: sz?.size ?? 0, free: sz?.free ?? 0 };
}

/**
 * The extroot sections of the `fstab` config (an array of sections in file order): Orbo's own
 * (`orbo_extroot`) and any other enabled mount with target /overlay (made by hand).
 * → { orbo: section or null, manual: bool }.
 */
function extroot_sections(sections) {
	let orbo = null, manual = false;

	for (let s in sections ?? []) {
		if (s?.['.type'] != 'mount')
			continue;

		if (s['.name'] == SEC_EXTROOT)
			orbo = s;
		else if (s.target == '/overlay' && s.enabled != '0')
			manual = true;
	}

	return { orbo, manual };
}

/**
 * The extroot state. `secs`: extroot_sections; `overlay_uuid`: UUID of the device mounted at
 * /overlay (null when unknown); `boot_id`: this boot's id.
 * → { state, kind?, device?, uuid? }; state: `off`, `manual` (extroot made by hand: Orbo leaves it
 * alone), `pending` (set up during this boot: restart to use it), `active`, `missing` (set up
 * before this boot, but the router started without it: drive not found, or block-mount could not
 * use it), `stopping` (turned off, still in use until the restart).
 */
function extroot_state(secs, overlay_uuid, boot_id) {
	const s = secs?.orbo;
	const on = s != null && s.enabled != '0';
	const used = s?.uuid != null && overlay_uuid != null && s.uuid == overlay_uuid;
	let state;

	if (used)
		state = on ? 'active' : 'stopping';
	else if (secs?.manual)
		state = 'manual';
	else if (!on)
		state = 'off';
	else
		state = (s.orbo_boot != null && s.orbo_boot == boot_id) ? 'pending' : 'missing';

	const out = { state };

	if (s && state != 'off' && state != 'manual') {
		out.kind = s.orbo_kind == 'flash' ? 'flash' : 'drive';

		if (s.orbo_device)
			out.device = s.orbo_device;

		if (s.uuid)
			out.uuid = s.uuid;
	}

	return out;
}

/**
 * The flash report and the one action Orbo may offer.
 * `c`: { parts (parse_mtd), ubi (read_ubi), mounts (parse_mounts), overlay (overlay_of),
 *        ubiblocks: ['ubiblock0_1', …] (from /sys/class/block), ubi_magic: { index: bool }
 *        (unattached partitions whose first bytes are `UBI#`), extroot (extroot_state),
 *        block_ubi: `block info` lists UBI volumes (null when block-mount is missing) }.
 * → { parts: [{ index, name, size, role, ubi?, ubi_image?, in_use }],
 *     ubi: [{ device, mtd, size, free, leb_size, overlay, volumes: [{ id, name, size, role, in_use }] }],
 *     verdict: 'action' | 'info' | 'none', notes: [codes], offer: { ubi, size, reuse } | null }.
 */
function flash_plan(c) {
	const notes = [];
	const note = (n) => { if (index(notes, n) < 0) push(notes, n); };
	const mounted = {};
	const refs = [];

	for (let m in c.mounts ?? []) {
		mounted[m.device] = true;

		const r = ubi_ref(m.device);

		if (r)
			push(refs, r);
	}

	for (let b in c.ubiblocks ?? []) {
		const r = ubi_ref(b);

		if (r)
			push(refs, r);
	}

	const oref = ubi_ref(c.overlay?.device);
	const attached = {};
	const ubis = [];
	let home = null;

	for (let u in c.ubi ?? []) {
		if (u.mtd != null)
			attached[u.mtd] = u.device;

		const vols = [];
		let holds = false;

		for (let v in u.volumes) {
			const role = volume_role(v.name);
			const used = length(filter(refs, (r) => ref_is(r, u.device, v))) > 0;

			if (ref_is(oref, u.device, v))
				holds = true;

			push(vols, { id: v.id, name: v.name, size: v.size, role, in_use: used || role == 'system' });

			if (role == 'unknown' && !used)
				note('unknown-volume');
		}

		const x = { device: u.device, mtd: u.mtd, size: u.size, free: u.free, leb_size: u.leb_size, overlay: holds, volumes: vols };

		push(ubis, x);

		if (holds)
			home = { info: u, view: x };
		else if (u.free >= MIN_VOLUME)
			note('other-ubi');
	}

	const parts = [];

	for (let p in c.parts ?? []) {
		const role = mtd_role(p.name);
		const x = { index: p.index, name: p.name, size: p.size, role };

		if (attached[p.index] != null)
			x.ubi = attached[p.index];
		else if (c.ubi_magic?.[p.index])
			x.ubi_image = true;

		x.in_use = x.ubi != null || !!mounted[`/dev/mtdblock${p.index}`] || role == 'boot' || role == 'calibration';
		push(parts, x);

		if (!x.in_use && (role == 'backup' || x.ubi_image))
			note('backup-firmware');
	}

	let offer = null;
	const ex = c.extroot?.state ?? 'off';

	if (!c.overlay)
		note('no-overlay');
	else if (ex != 'off')
		note('extroot');
	else if (!length(parts) && !length(ubis))
		note('no-mtd');
	else if (!home)
		note(c.overlay.fs == 'jffs2' ? 'nor' : 'not-ubi');
	else {
		const u = home.info;
		let reserve = 0, free = u.free, reuse = false;

		for (let v in home.view.volumes) {
			if (v.name == 'kernel' || v.name == 'rootfs' || v.name == 'ubi_rootfs')
				reserve += v.size;

			if (v.role == 'orbo' && !v.in_use) {
				free += v.size;
				reuse = true;
			}
		}

		reserve = max(reserve, RESERVE);

		const lebs = int((free - reserve) / u.leb_size);
		const size = lebs > 0 ? lebs * u.leb_size : 0;

		if (c.block_ubi === false)
			note('no-ubifs-extroot');
		else if (size >= MIN_VOLUME && size >= (c.overlay.size ?? 0) + MIN_GAIN)
			offer = { ubi: u.device, size, reuse };
		else
			note(u.free < u.leb_size * 8 ? 'ubi-full' : 'ubi-small');
	}

	let verdict = offer ? 'action' : 'none';

	if (!offer)
		for (let n in ['unknown-volume', 'backup-firmware', 'other-ubi'])
			if (index(notes, n) >= 0)
				verdict = 'info';

	return { parts, ubi: ubis, verdict, notes, offer };
}

/**
 * Why `drive` (a storage drive from status) cannot become the install space, or null.
 * `overlay`: overlay_of. → 'too-small' | 'is-overlay'.
 */
function drive_issue(drive, overlay) {
	if (overlay && drive.device == overlay.device)
		return 'is-overlay';

	const size = drive.size ?? 0;

	if (size < MIN_DRIVE || size <= (overlay?.size ?? 0))
		return 'too-small';

	return null;
}

/** The UUID of `dev` in parsed `block info` (storage.parse_block_info), or null. */
function uuid_of(info, dev) {
	const u = info?.[dev]?.UUID;

	return (u != null && u != '') ? u : null;
}

/** Whether `block info` lists UBI volumes (fstools built with UBIFS extroot). */
function block_lists_ubi(info) {
	for (let d in keys(info ?? {}))
		if (match(d, /^\/dev\/ubi[0-9]+_[0-9]+$/))
			return true;

	return false;
}

/** The job file's view: stale running jobs (no update for STALE seconds) are failed. */
function job_view(job, now) {
	if (type(job) != 'object' || job.state == null)
		return null;

	const out = { ...job };

	if (out.state == 'running' && now - (out.at ?? 0) > STALE) {
		out.state = 'failed';
		out.error = 'stale';
	}

	return out;
}

export {
	MiB, VOLUME, SEC_EXTROOT, SEC_RWM, MIN_VOLUME, MIN_GAIN, RESERVE, MIN_DRIVE, STALE,
	parse_mtd, mtd_role, volume_role, read_ubi, ubi_ref, overlay_of, extroot_sections, extroot_state,
	flash_plan, drive_issue, uuid_of, block_lists_ubi, job_view
};
