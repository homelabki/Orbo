// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.firmware`, online firmware upgrade that keeps the installed
// packages (Attended Sysupgrade, #252, docs/api.md).
//
// No daemon and nothing scheduled: `check` and `build` (explicit user actions) launch the one-shot
// runner /usr/libexec/orbo-asu detached and return at once; `status` reads the state it writes to
// /tmp/orbo/firmware. One run at a time (a lock directory). A finished build leaves the image in
// orbo.system's upload slot, already checked: `orbo.system sysupgrade` flashes it.

'use strict';

import { readfile, open, rename, mkdir, rmdir, unlink, stat, readlink, lsdir, realpath } from 'fs';
import { connect } from 'ubus';
import * as A from 'orbo.asu';
import * as S from 'orbo.system';
import { proc } from 'orbo.proc';

const P = proc({ readlink, lsdir, realpath });

const DIR = getenv('ORBO_FIRMWARE_DIR') ?? A.DIR;
const SYS_DIR = getenv('ORBO_SYSTEM_DIR') ?? S.DIR;
const RUNNER = getenv('ORBO_ASU_BIN') ?? '/usr/libexec/orbo-asu';
/** The runner is a ucode script: its process runs the interpreter. */
const UCODE = '/usr/bin/ucode';
/** A lock without a pid yet: the runner is starting. */
const START_GRACE = 15;

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 5);
	return conn;
}

function load(path) {
	try {
		return json(readfile(path) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function save(path, data) {
	const tmp = `${path}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(sprintf('%J', data));
	f.close();

	return rename(tmp, path);
}

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, STATUS[kind]);
	return null;
}

function guard(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.firmware: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function lock_time() {
	return stat(`${DIR}/lock`)?.mtime;
}

/** The runner holds the lock and is alive (#241: by executable). */
function running(st) {
	const lock = lock_time();

	if (lock == null)
		return false;

	if (type(st?.pid) == 'int')
		return P.pid_running(st.pid, P.real(UCODE));

	return time() - lock <= START_GRACE;
}

function view_status() {
	const st = load(`${DIR}/state.json`);
	const out = A.view(st, running(st), time());
	const b = bus()?.call('system', 'board');

	out.current = {
		version: b?.release?.version ?? null,
		revision: b?.release?.revision ?? null,
		target: b?.release?.target ?? null,
		board: b?.board_name ?? null,
	};
	out.ram_max = S.upload_max(readfile('/proc/meminfo'));

	// The image is gone (uploadCancel, another upload, a reboot): a `ready` state no longer holds.
	if (out.state == 'ready' && load(`${SYS_DIR}/upload.json`)?.source != 'asu') {
		out.state = 'checked';
		delete out.image;
	}

	return out;
}

function m_status(req) {
	return view_status();
}

function start(req, cmd, args) {
	const version = args.version ?? '';

	if (version != '' && !A.valid_version(version))
		return fail(req, 'invalid', 'version is not a valid OpenWrt version', { version: 'bad-value' });

	if (cmd == 'build' && version == '')
		return fail(req, 'invalid', 'version is required', { version: 'required' });

	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);

	if (!mkdir(`${DIR}/lock`, 0700)) {
		if (running(load(`${DIR}/state.json`)))
			return fail(req, 'conflict', 'a firmware check or build is already running');

		// The previous run died without cleaning up: take over its lock.
		rmdir(`${DIR}/lock`);

		if (!mkdir(`${DIR}/lock`, 0700))
			return fail(req, 'conflict', 'a firmware check or build is already running');
	}

	unlink(`${DIR}/cancel`);
	save(`${DIR}/state.json`, { state: 'checking', action: cmd, started: time() });

	// Detached one-shot process: the shell backgrounds it and returns at once.
	system(`${RUNNER} ${cmd}${version != '' ? ' ' + S.sh_quote(version) : ''} </dev/null >/dev/null 2>&1 &`);

	return view_status();
}

function m_check(req, args) {
	return start(req, 'check', args);
}

function m_build(req, args) {
	return start(req, 'build', args);
}

function m_cancel(req) {
	const st = load(`${DIR}/state.json`);

	if (running(st)) {
		const f = open(`${DIR}/cancel`, 'w', 0600);

		if (f) {
			f.write('1\n');
			f.close();
		}

		return view_status();
	}

	rmdir(`${DIR}/lock`);

	// Not running: forget the result, and the built image with it (never a manual upload).
	if (load(`${SYS_DIR}/upload.json`)?.source == 'asu') {
		unlink(`${SYS_DIR}/upload`);
		unlink(`${SYS_DIR}/upload.json`);
	}

	unlink(`${DIR}/state.json`);

	return view_status();
}

return {
	'orbo.firmware': {
		status: { args: {}, call: guard(m_status) },
		check: { args: { version: '' }, call: guard(m_check) },
		build: { args: { version: '' }, call: guard(m_build) },
		cancel: { args: {}, call: guard(m_cancel) },
	},
};
