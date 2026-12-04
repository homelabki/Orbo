// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.storage` (#77, docs/api.md › orbo.storage).
//
// USB drives and the services that share them. Everything optional: block-mount and the USB and
// file-system kmods (feature `storage`), ksmbd-server (feature `smb`), minidlna (feature `dlna`).
// Shares are UCI (`ksmbd`, `minidlna`), staged through orbo.apply by the UI; this plugin only reads
// the drives and mounts or unmounts them:
// - status: the drives, automount, whether ksmbd and minidlna are installed and running;
// - mount: automount on (`fstab.@global[0].anon_mount`, committed directly: not network-affecting),
//   then `block mount`;
// - eject: unmount one drive (never a system device);
// - folders: the sub-folders of a drive or share folder, for DLNA indexing (#171).
// SMB users (#170) are UCI too (`ksmbd` sections `orbo_user`); /usr/libexec/orbo-smb-users writes
// them to ksmbd's password file when procd reports a `ksmbd` change.
// No daemon; read on each call. Processes started: `block info`, `df -kP`, `block mount`, `umount`.
// install space (#251): `space` reads the overlay, Orbo's extroot and the flash layout (read-only:
// /proc/mtd, /sys/class/ubi, the first 4 bytes of unattached MTD partitions); `useDrive` and
// `useFlash` start /usr/libexec/orbo-space detached (format or new UBI volume, fstab, overlay copy);
// `stopExtra` turns Orbo's extroot off; `removeVolume` deletes Orbo's unused `orbo_extra` volume.

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as S from 'orbo.storage';
import * as X from 'orbo.space'; // install space (#251)
import { proc } from 'orbo.proc';

const P = proc(fs);

const BLOCK = '/sbin/block';
const KSMBD_INIT = '/etc/init.d/ksmbd';
const DLNA_INIT = '/etc/init.d/minidlna';

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	const code = { 'not-found': UBUS_STATUS_NOT_FOUND, invalid: UBUS_STATUS_INVALID_ARGUMENT }[kind] ?? UBUS_STATUS_UNKNOWN_ERROR;

	req.reply({ error }, code);
	return null;
}

function guarded(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.storage: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function run(cmd) {
	const p = fs.popen(cmd, 'r');

	if (!p)
		return '';

	const out = p.read('all');

	p.close();
	return out ?? '';
}

const has_block = () => !!fs.access(BLOCK);
/** A process of `/usr/sbin/<name>`, by executable (#241: a `pidof` subprocess from rpcd proved unreliable). */
const running = (name) => P.find_exe(P.real(`/usr/sbin/${name}`)) != null;

function fstab_global(c) {
	let sec = null;

	c.foreach('fstab', 'global', (s) => { sec ??= s['.name']; });
	return sec;
}

function automount() {
	if (!has_block())
		return false;

	const c = cursor();
	const sec = fstab_global(c);

	return sec != null && c.get('fstab', sec, 'anon_mount') == '1';
}

function read_drives() {
	const mounts = S.parse_mounts(fs.readfile('/proc/mounts'));
	const parts = S.parse_partitions(fs.readfile('/proc/partitions'));
	const devnums = [];

	for (let mp in S.SYSTEM_MOUNTS) {
		const st = fs.stat(mp);

		if (st?.dev?.major != null)
			push(devnums, `${st.dev.major}:${st.dev.minor}`);
	}

	const sys = S.system_disks(mounts, parts, devnums, fs.readfile('/proc/cmdline'));
	const usb = {};

	for (let p in parts) {
		if (!S.candidate(p.name))
			continue;

		const disk = S.disk_of(p.name);

		if (usb[disk] == null)
			usb[disk] = index(fs.readlink(`/sys/block/${disk}`) ?? '', '/usb') >= 0;
	}

	const found = filter(parts, (p) => S.candidate(p.name) && !sys[S.disk_of(p.name)]);
	const any_mounted = length(filter(mounts, (m) => length(filter(found, (p) => m.device == `/dev/${p.name}`)) > 0)) > 0;
	const info = length(found) && has_block() ? S.parse_block_info(run(`${BLOCK} info 2>/dev/null`)) : {};
	const df = any_mounted ? S.parse_df(run('df -kP 2>/dev/null')) : {};

	return { mounts, list: S.drives(parts, mounts, info, df, sys, usb) };
}

function status() {
	const smb = !!fs.access(KSMBD_INIT), dlna = !!fs.access(DLNA_INIT);

	return {
		drives: read_drives().list,
		automount: automount(),
		smb: { installed: smb, running: smb && running('ksmbd.mountd') },
		dlna: { installed: dlna, running: dlna && running('minidlnad') },
	};
}

function m_status(req) {
	return status();
}

function m_mount(req) {
	if (!has_block())
		return fail(req, 'not-found', 'block-mount is not installed', { package: 'not-found' });

	const c = cursor();
	const sec = fstab_global(c) ?? c.add('fstab', 'global');

	c.set('fstab', sec, 'anon_mount', '1');
	c.set('fstab', sec, 'auto_mount', '1');
	c.commit('fstab');
	system(`${BLOCK} mount >/dev/null 2>&1`);

	return status();
}

function m_eject(req, args) {
	const bad = S.device_issue(args.device);

	if (bad)
		return fail(req, 'invalid', 'device must be a drive from status', bad);

	const d = read_drives();
	let drive = null;

	for (let x in d.list)
		if (x.device == args.device)
			drive = x;

	if (!drive)
		return fail(req, 'not-found', `${args.device} is not a drive`, { device: 'not-found' });

	for (let mp in S.mounts_of(d.mounts, drive.device))
		if (system(`umount ${S.shquote(mp)} >/dev/null 2>&1`) != 0)
			return fail(req, 'conflict', `${mp} is in use`, { device: 'in-use' });

	return status();
}

/** Mount points of the drives and the ksmbd share folders: where `folders` may look. */
function folder_roots(list) {
	const roots = [];

	for (let d in list)
		if (d.mount)
			push(roots, d.mount);

	cursor().foreach('ksmbd', 'share', (s) => {
		if (type(s.path) == 'string')
			push(roots, replace(s.path, /\/+$/, ''));
	});

	return roots;
}

function m_folders(req, args) {
	const bad = S.folder_issue(args.path, folder_roots(read_drives().list));

	if (bad)
		return fail(req, 'invalid', 'path must be a drive or share folder', bad);

	const dir = replace(args.path, /\/+$/, '');
	const st = fs.stat(dir);

	if (st?.type != 'directory')
		return fail(req, 'not-found', `${dir} is not a folder`, { path: 'not-found' });

	return { path: dir, folders: S.folder_names(fs.lsdir(dir), (e) => fs.stat(`${dir}/${e}`)?.type == 'directory') };
}

/* ── install space (#251) ─────────────────────────────────────────────── */

const SPACE_DIR = getenv('ORBO_SPACE_DIR') ?? '/tmp/orbo/space';
const SPACE_BIN = getenv('ORBO_SPACE_BIN') ?? '/usr/libexec/orbo-space';
const MKFS = '/usr/sbin/mkfs.ext4';
const UBIMKVOL = '/usr/sbin/ubimkvol';
const UBIRMVOL = '/usr/sbin/ubirmvol';
const RWM_FSTAB = '/rwm/upper/etc/config/fstab';

function load_job() {
	try {
		return X.job_view(json(fs.readfile(`${SPACE_DIR}/job.json`) ?? 'null'), time());
	}
	catch (e) {
		return null;
	}
}

function save_job(job) {
	fs.mkdir('/tmp/orbo', 0755);
	fs.mkdir(SPACE_DIR, 0700);

	const f = fs.open(`${SPACE_DIR}/job.json.tmp`, 'w', 0600);

	if (!f)
		return false;

	f.write(sprintf('%J', job));
	f.close();
	return fs.rename(`${SPACE_DIR}/job.json.tmp`, `${SPACE_DIR}/job.json`);
}

/** The first bytes of an MTD partition are `UBI#` (read-only, 4 bytes). */
function ubi_magic(n) {
	const f = fs.open(`/dev/mtd${n}`, 'r');

	if (!f)
		return false;

	const b = f.read(4);

	f.close();
	return substr(b ?? '', 0, 4) == 'UBI#';
}

function fstab_sections() {
	const out = [];

	cursor().foreach('fstab', null, (s) => push(out, s));
	return out;
}

function read_space() {
	const mounts = S.parse_mounts(fs.readfile('/proc/mounts'));
	const has_overlay = length(filter(mounts, (m) => m.mount == '/overlay')) > 0;
	const overlay = X.overlay_of(mounts, has_overlay ? S.parse_df(run('df -kP /overlay 2>/dev/null')) : {});
	const block = has_block();
	const info = block ? S.parse_block_info(run(`${BLOCK} info 2>/dev/null`)) : null;
	const ex = X.extroot_state(X.extroot_sections(fstab_sections()), overlay ? X.uuid_of(info, overlay.device) : null,
		trim(fs.readfile('/proc/sys/kernel/random/boot_id') ?? ''));

	if (ex.state == 'pending' || ex.state == 'missing')
		ex.revertable = true;
	else if (ex.state == 'active')
		ex.revertable = length(filter(mounts, (m) => m.mount == '/rwm')) > 0 && !!fs.access(RWM_FSTAB);
	else
		ex.revertable = false;

	if (!overlay)
		ex.blocked = 'no-overlay';
	else if (!block)
		ex.blocked = 'no-block';
	else if (!fs.access(MKFS))
		ex.blocked = 'no-mkfs';

	const parts = X.parse_mtd(fs.readfile('/proc/mtd'));
	const ubi = X.read_ubi(fs.readfile, fs.lsdir);
	const attached = {};

	for (let u in ubi)
		attached[u.mtd] = true;

	const magic = {};

	for (let p in parts) {
		const role = X.mtd_role(p.name);

		if (!attached[p.index] && role != 'boot' && role != 'calibration' && p.size >= X.MiB)
			magic[p.index] = ubi_magic(p.index);
	}

	const flash = X.flash_plan({
		parts, ubi, mounts, overlay, extroot: ex, ubi_magic: magic,
		ubiblocks: filter(fs.lsdir('/sys/class/block') ?? [], (b) => match(b, /^ubiblock/)),
		block_ubi: info != null ? X.block_lists_ubi(info) : null,
	});

	if (flash.offer && (!block || !fs.access(UBIMKVOL)))
		flash.needs = 'ubi';

	if (overlay)
		overlay.extroot = ex.state == 'active' || ex.state == 'stopping';

	return { overlay, extroot: ex, flash, job: load_job() };
}

function m_space(req) {
	return read_space();
}

const apk_running = () => P.find_exe(P.real('/usr/bin/apk')) != null;

/** Common checks before a job: null when it may start. */
function job_issue(req, sp) {
	if (sp.job?.state == 'running')
		return fail(req, 'conflict', 'a job is running', { job: 'running' }) ?? true;

	if (!sp.overlay)
		return fail(req, 'conflict', 'this system has no overlay to move', { overlay: 'not-supported' }) ?? true;

	if (sp.extroot.state != 'off')
		return fail(req, 'conflict', 'extra install space is already set up', { extroot: sp.extroot.state }) ?? true;

	if (apk_running())
		return fail(req, 'conflict', 'apk is running', { job: 'apk' }) ?? true;

	return null;
}

function start(job, args) {
	save_job({ ...job, state: 'running', step: 'prepare', at: time() });
	system(`${SPACE_BIN} ${join(' ', map(args, S.shquote))} </dev/null >/dev/null 2>&1 &`);
}

function m_use_drive(req, args) {
	const bad = S.device_issue(args.device);

	if (bad)
		return fail(req, 'invalid', 'device must be a drive from status', bad);

	if (args.confirm !== args.device)
		return fail(req, 'invalid', 'confirm must repeat the device', { confirm: 'required' });

	const sp = read_space();

	if (job_issue(req, sp))
		return null;

	if (!has_block())
		return fail(req, 'not-found', 'block-mount is not installed', { package: 'block-mount' });

	if (!fs.access(MKFS))
		return fail(req, 'not-found', 'mkfs.ext4 is not installed', { package: 'e2fsprogs' });

	let drive = null;

	for (let x in read_drives().list)
		if (x.device == args.device)
			drive = x;

	if (!drive)
		return fail(req, 'not-found', `${args.device} is not a drive`, { device: 'not-found' });

	const issue = X.drive_issue(drive, sp.overlay);

	if (issue)
		return fail(req, 'invalid', `${args.device} cannot hold the install space`, { device: issue });

	start({ kind: 'drive', device: drive.device }, ['drive', drive.device]);
	return m_space(req);
}

function m_use_flash(req, args) {
	const sp = read_space();

	if (job_issue(req, sp))
		return null;

	const o = sp.flash.offer;

	if (!o)
		return fail(req, 'conflict', 'no unused flash Orbo can use', { flash: 'none' });

	if (args.size !== o.size)
		return fail(req, 'conflict', 'the flash changed: read space again', { size: 'changed' });

	if (!has_block())
		return fail(req, 'not-found', 'block-mount is not installed', { package: 'block-mount' });

	if (!fs.access(UBIMKVOL) || (o.reuse && !fs.access(UBIRMVOL)))
		return fail(req, 'not-found', 'ubi-utils is not installed', { package: 'ubi-utils' });

	start({ kind: 'flash', device: `${o.ubi}:${X.VOLUME}`, size: o.size }, ['flash', o.ubi, `${o.size}`, o.reuse ? '1' : '0']);
	return m_space(req);
}

function m_stop_extra(req) {
	const sp = read_space();
	const ex = sp.extroot;

	if (sp.job?.state == 'running')
		return fail(req, 'conflict', 'a job is running', { job: 'running' });

	if (!ex.revertable)
		return fail(req, 'conflict', 'Orbo cannot turn this off', { extroot: ex.state });

	if (ex.state == 'active') {
		const q = "uci -q -c /rwm/upper/etc/config";

		if (system(`${q} set fstab.${X.SEC_EXTROOT}.enabled=0 && { ${q} set fstab.${X.SEC_RWM}.enabled=0; ${q} commit fstab; }`) != 0)
			return fail(req, 'unknown', 'cannot write the flash fstab');
	}

	const c = cursor();

	c.set('fstab', X.SEC_EXTROOT, 'enabled', '0');

	if (c.get('fstab', X.SEC_RWM) != null)
		c.set('fstab', X.SEC_RWM, 'enabled', '0');

	c.commit('fstab');
	return m_space(req);
}

function m_remove_volume(req) {
	const sp = read_space();

	if (sp.job?.state == 'running')
		return fail(req, 'conflict', 'a job is running', { job: 'running' });

	if (sp.extroot.state != 'off' && sp.extroot.state != 'manual')
		return fail(req, 'conflict', 'extra install space is in use', { extroot: sp.extroot.state });

	let ubi = null;

	for (let u in sp.flash.ubi)
		for (let v in u.volumes)
			if (v.role == 'orbo' && !v.in_use)
				ubi = u.device;

	if (!ubi)
		return fail(req, 'not-found', `no unused ${X.VOLUME} volume`, { volume: 'not-found' });

	if (!fs.access(UBIRMVOL))
		return fail(req, 'not-found', 'ubi-utils is not installed', { package: 'ubi-utils' });

	if (system(`${UBIRMVOL} /dev/${ubi} -N ${X.VOLUME} >/dev/null 2>&1`) != 0)
		return fail(req, 'conflict', `${X.VOLUME} is in use`, { volume: 'in-use' });

	return m_space(req);
}

return {
	'orbo.storage': {
		status: { args: {}, call: guarded(m_status) },
		mount: { args: {}, call: guarded(m_mount) },
		eject: { args: { device: '' }, call: guarded(m_eject) },
		folders: { args: { path: '' }, call: guarded(m_folders) },
		// install space (#251)
		space: { args: {}, call: guarded(m_space) },
		useDrive: { args: { device: '', confirm: '' }, call: guarded(m_use_drive) },
		useFlash: { args: { size: 0 }, call: guarded(m_use_flash) },
		stopExtra: { args: {}, call: guarded(m_stop_extra) },
		removeVolume: { args: {}, call: guarded(m_remove_volume) },
	},
};
