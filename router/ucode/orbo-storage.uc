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

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as S from 'orbo.storage';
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

return {
	'orbo.storage': {
		status: { args: {}, call: guarded(m_status) },
		mount: { args: {}, call: guarded(m_mount) },
		eject: { args: { device: '' }, call: guarded(m_eject) },
		folders: { args: { path: '' }, call: guarded(m_folders) },
	},
};
