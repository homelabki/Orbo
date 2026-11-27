// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// storage (#77): pure helpers for router/ucode/orbo-storage.uc, unit-tested on the host.
//
// The drives are the block devices that are not the router's own: sd*, vd*, nvme* and mmcblk*
// partitions (or a whole disk without a partition table), never mtdblock*, ubi*, loop*, zram*, ram*,
// and never a partition of a disk that holds `/`, `/rom`, `/overlay` or `/boot`. Sources:
// /proc/partitions, /proc/mounts, `block info` (block-mount) and `df -kP`.

'use strict';

/** Mount points of the system itself: their disks are never offered. */
const SYSTEM_MOUNTS = ['/', '/rom', '/overlay', '/boot', '/boot/efi'];
/** Drives returned at most. */
const MAX_DRIVES = 32;

const CANDIDATE = /^(sd[a-z]+[0-9]*|vd[a-z]+[0-9]*|nvme[0-9]+n[0-9]+(p[0-9]+)?|mmcblk[0-9]+(p[0-9]+)?)$/;

/** `/proc/mounts` escapes space, tab, newline and backslash as octal (`\040`). */
function unescape(s) {
	return replace(s, /\\([0-7]{3})/g, (m, o) => chr(int(o, 8)));
}

/** /proc/mounts → [{ device, mount, fs }], in file order. */
function parse_mounts(text) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) < 3 || f[0] == '')
			continue;

		push(out, { device: unescape(f[0]), mount: unescape(f[1]), fs: f[2] });
	}

	return out;
}

/** /proc/partitions → [{ major, minor, blocks, name }] (blocks of 1 KiB). */
function parse_partitions(text) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) != 4 || !match(f[0], /^[0-9]+$/) || !match(f[1], /^[0-9]+$/) || !match(f[2], /^[0-9]+$/))
			continue;

		push(out, { major: int(f[0]), minor: int(f[1]), blocks: int(f[2]), name: f[3] });
	}

	return out;
}

/** `block info` → { '/dev/sda1': { UUID, LABEL, TYPE, VERSION, MOUNT, … } }. */
function parse_block_info(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^(\/dev\/[^:]+): (.*)$/);

		if (!m)
			continue;

		const kv = {};

		for (let p in match(m[2], /([A-Z_]+)="([^"]*)"/g) ?? [])
			kv[p[1]] = p[2];

		out[m[1]] = kv;
	}

	return out;
}

/** `df -kP` → { mount: { size, free } } in bytes. */
function parse_df(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) < 6 || !match(f[1], /^[0-9]+$/) || !match(f[3], /^[0-9]+$/))
			continue;

		out[join(' ', slice(f, 5))] = { size: int(f[1]) * 1024, free: int(f[3]) * 1024 };
	}

	return out;
}

/** The disk a partition is on: sda1 → sda, mmcblk0p2 → mmcblk0, nvme0n1p1 → nvme0n1. */
function disk_of(name) {
	name = replace(name ?? '', /^\/dev\//, '');

	const m = match(name, /^(mmcblk[0-9]+|nvme[0-9]+n[0-9]+)p[0-9]+$/) ??
		match(name, /^((sd|vd|hd|xvd)[a-z]+)[0-9]+$/) ??
		match(name, /^(mmcblk[0-9]+)boot[0-9]+$/);

	return m ? m[1] : name;
}

/** A device name a drive can have (before the system disks are taken out). */
function candidate(name) {
	return type(name) == 'string' && !!match(name, CANDIDATE);
}

/**
 * Disks that hold the system: those of the devices mounted at SYSTEM_MOUNTS, of the devices with
 * the `major:minor` numbers in `devnums` (stat of those mount points, for `/dev/root`), and of the
 * `root=/dev/…` kernel argument in `cmdline`.
 */
function system_disks(mounts, parts, devnums, cmdline) {
	const out = {};

	for (let m in mounts)
		if (m.mount in SYSTEM_MOUNTS && index(m.device, '/dev/') == 0)
			out[disk_of(m.device)] = true;

	for (let n in devnums ?? [])
		for (let p in parts)
			if (`${p.major}:${p.minor}` == n)
				out[disk_of(p.name)] = true;

	const root = match(cmdline ?? '', /(^|[ \t])root=\/dev\/([^ \t\n]+)/);

	if (root)
		out[disk_of(root[2])] = true;

	delete out.root;
	return out;
}

/**
 * The drive list. `parts`, `mounts`: parsed above; `info`: parse_block_info (or {} without
 * block-mount); `df`: parse_df; `sys`: system_disks; `usb`: { disk: true } for USB-attached disks.
 * Each drive: { device, label?, fs?, uuid?, mount (null when not mounted), size?, free?, usb }.
 */
function drives(parts, mounts, info, df, sys, usb) {
	const names = {};

	for (let p in parts)
		if (candidate(p.name))
			names[p.name] = p;

	// A disk with partitions is listed by its partitions; one without (a "superfloppy" stick) as is.
	const has_parts = {};

	for (let n in keys(names))
		if (disk_of(n) != n)
			has_parts[disk_of(n)] = true;

	const out = [];

	for (let n in sort(keys(names))) {
		const p = names[n], disk = disk_of(n);

		if (sys[disk] || (disk == n && has_parts[n]) || p.blocks <= 1)
			continue;

		const dev = `/dev/${n}`;
		const bi = info?.[dev] ?? {};

		if (bi.TYPE == 'swap')
			continue;

		let mount = null, mfs = null;

		for (let m in mounts)
			if (m.device == dev) {
				mount = m.mount;
				mfs = m.fs;
				break;
			}

		const d = { device: dev };

		if (bi.LABEL != null && bi.LABEL != '')
			d.label = bi.LABEL;

		const fs = (bi.TYPE != null && bi.TYPE != '') ? bi.TYPE : mfs;

		if (fs)
			d.fs = fs;

		if (bi.UUID != null && bi.UUID != '')
			d.uuid = bi.UUID;

		d.mount = mount;

		const sz = mount != null ? df?.[mount] : null;

		if (sz) {
			d.size = sz.size;
			d.free = sz.free;
		}
		else {
			d.size = p.blocks * 1024;
		}

		d.usb = !!usb?.[disk];
		push(out, d);

		if (length(out) >= MAX_DRIVES)
			break;
	}

	return out;
}

/** Mount points of `device`, deepest first (what eject unmounts). */
function mounts_of(mounts, device) {
	const out = [];

	for (let m in mounts)
		if (m.device == device && !(m.mount in out))
			unshift(out, m.mount);

	return out;
}

/** A path quoted for sh. */
function shquote(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
}

/** `eject` argument problems: { device: code } or null. */
function device_issue(dev) {
	if (dev == null || dev == '')
		return { device: 'required' };

	if (type(dev) != 'string' || !match(dev, /^\/dev\/[A-Za-z0-9]{1,32}$/))
		return { device: 'bad-value' };

	return null;
}

/* ── SMB users (#170) ─────────────────────────────────────────────────── */

/** ksmbd user names Orbo writes: what `valid users` and ksmbdpwd.db accept without quoting. */
const USER_NAME = /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$/;

/** An NT hash (MD4 of the UTF-16LE password, 16 bytes) in base64, as ksmbd.adduser stores it. */
const NT_HASH = /^[A-Za-z0-9+\/]{21}[AQgw]==$/;

const MAX_USERS = 64;

/**
 * The users of the `ksmbd` UCI config: sections of type `orbo_user` with `name` and
 * `password_hash`, in file order. Invalid or repeated names are skipped (the first one wins).
 */
function smb_users(sections) {
	const out = [], seen = {};

	for (let s in sections ?? []) {
		if (s?.['.type'] != 'orbo_user' || length(out) >= MAX_USERS)
			continue;

		const name = s.name, hash = s.password_hash;

		if (type(name) != 'string' || !match(name, USER_NAME) || type(hash) != 'string' || !match(hash, NT_HASH))
			continue;

		if (seen[lc(name)])
			continue;

		seen[lc(name)] = true;
		push(out, { name, hash });
	}

	return out;
}

/** The names in a list file (one per line), e.g. the users Orbo wrote last time. */
function names_of(text) {
	return filter(map(split(text ?? '', '\n'), (l) => trim(l)), (l) => match(l, USER_NAME) != null);
}

/**
 * The new /etc/ksmbd/ksmbdpwd.db (`name:base64\n` lines). Lines of users Orbo did not write
 * (`managed`: the names it wrote last time) are kept as they are; Orbo's own lines are replaced by
 * `users`. Returns { text, names } (names: what Orbo wrote now, for the next run).
 */
function pwdb(existing, managed, users) {
	const drop = {};
	const lines = [];

	for (let n in managed ?? [])
		drop[n] = true;

	for (let u in users)
		drop[u.name] = true;

	for (let l in split(existing ?? '', '\n')) {
		if (l == '')
			continue;

		const name = substr(l, 0, index(l, ':'));

		if (index(l, ':') < 0 || !drop[name])
			push(lines, l);
	}

	for (let u in users)
		push(lines, `${u.name}:${u.hash}`);

	return { text: length(lines) ? join('\n', lines) + '\n' : '', names: map(users, (u) => u.name) };
}

/* ── DLNA folders (#171) ───────────────────────────────────────────────── */

const MAX_FOLDERS = 200;

/**
 * `folders` argument problems: { path: code } or null. `roots`: the mount points of the drives and
 * the ksmbd share paths; the path must be one of them or below one, absolute, without `.` or `..`.
 */
function folder_issue(path, roots) {
	if (path == null || path == '')
		return { path: 'required' };

	if (type(path) != 'string' || length(path) > 4096 || substr(path, 0, 1) != '/' || match(path, /[[:cntrl:]]/))
		return { path: 'bad-value' };

	for (let seg in split(path, '/'))
		if (seg == '.' || seg == '..')
			return { path: 'bad-value' };

	const p = replace(path, /\/+$/, '') || '/';

	for (let r in roots ?? [])
		if (r && r != '/' && (p == r || index(p, `${r}/`) == 0))
			return null;

	return { path: 'not-allowed' };
}

/** Folder names from an `lsdir` listing and their `stat` types: directories, no dot folders, sorted. */
function folder_names(entries, is_dir) {
	const out = [];

	for (let e in entries ?? [])
		if (type(e) == 'string' && substr(e, 0, 1) != '.' && !match(e, /[[:cntrl:]]/) && is_dir(e))
			push(out, e);

	return slice(sort(out), 0, MAX_FOLDERS);
}

export {
	SYSTEM_MOUNTS, MAX_DRIVES, parse_mounts, parse_partitions, parse_block_info, parse_df, disk_of,
	candidate, system_disks, drives, mounts_of, shquote, device_issue,
	USER_NAME, NT_HASH, MAX_USERS, smb_users, names_of, pwdb, MAX_FOLDERS, folder_issue, folder_names
};
