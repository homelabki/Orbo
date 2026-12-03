// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.system` (#66, docs/api.md): backups (`sysupgrade -b`),
// chunked uploads of a backup or a firmware image into RAM, the image check (`sysupgrade -T`),
// sysupgrade with or without settings, the weekly or daily reboot (one busybox crond line),
// restarting Wi-Fi and the factory reset, and the dashboard's quick toggles (#204). `status` also
// says whether LuCI is installed (#201).
//
// No daemon: sysupgrade, the factory reset and the Wi-Fi restart are one-shot commands started
// detached after a short delay, so the reply reaches the browser first. Restoring a backup is not
// done here: `orbo.wizard restore` stages it through safe apply (`upload: true` reads the archive
// uploaded with `uploadStart`/`uploadChunk`).

'use strict';

import { readfile, open, rename, mkdir, unlink, popen, stat } from 'fs';
import { cursor } from 'uci';
import * as S from 'orbo.system';

const DIR = getenv('ORBO_SYSTEM_DIR') ?? S.DIR;
const UPLOAD = `${DIR}/upload`;
const STATE = `${DIR}/upload.json`;
const CRONTAB = getenv('ORBO_CRONTAB') ?? '/etc/crontabs/root';
const SYSUPGRADE = '/sbin/sysupgrade';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

function fail(req, kind, message, fields, params) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	if (params)
		error.params = params;

	req.reply({ error }, STATUS[kind]);
	return null;
}

function guard(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.system: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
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

/** Writes `text` as is (atomically), for the crontab. */
function write_text(path, text) {
	const tmp = `${path}.orbo`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(text);
	f.close();

	return rename(tmp, path);
}

/** [output, exit code] of a command. */
function run(cmd) {
	const p = popen(cmd, 'r');

	if (!p)
		return [null, -1];

	const out = p.read('all');

	return [out, p.close()];
}

function upload_state() {
	const st = load(STATE);

	// The file went away (reboot, cancel) while its state stayed: nothing is uploaded.
	if (st != null && st.state != 'receiving' && stat(UPLOAD) == null)
		return null;

	return st;
}

function drop_upload() {
	unlink(UPLOAD);
	unlink(STATE);
}

function config_schedule() {
	return S.schedule(cursor().get_all('orbo', 'reboot'));
}

function schedule_view(s) {
	const out = { ...s };
	const next = S.next_run(s, time(), localtime, timelocal);

	if (next != null)
		out.next = next;

	return out;
}

function upload_max() {
	return S.upload_max(readfile('/proc/meminfo'));
}

function luci() {
	const st = stat(S.LUCI_CGI);

	return S.luci_view(st != null, st != null ? cursor().get_all('uhttpd', 'main') : null);
}

function view_status() {
	return {
		upload_max: upload_max(),
		chunk_max: S.CHUNK_MAX,
		backup_max: S.BACKUP_MAX,
		upload: S.upload_view(upload_state()),
		reboot: schedule_view(config_schedule()),
		luci: luci(),
	};
}

function m_status(req) {
	return view_status();
}

function m_backup(req) {
	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);

	const file = `${DIR}/backup.tar.gz`;

	unlink(file);

	// -k adds the list of installed packages (/etc/backup/installed_packages.txt).
	let r = run(`${SYSUPGRADE} -k -b ${S.sh_quote(file)} 2>&1`);

	if (r[1] != 0)
		r = run(`${SYSUPGRADE} -b ${S.sh_quote(file)} 2>&1`);

	const data = r[1] == 0 ? readfile(file) : null;

	unlink(file);

	if (data == null)
		return fail(req, 'unknown', `sysupgrade -b failed: ${trim(r[0] ?? '')}`);

	if (length(data) > S.BACKUP_SEND_MAX)
		return fail(req, 'unknown', 'The backup is too large to download through the browser',
			null, { size: length(data), max: S.BACKUP_SEND_MAX });

	let host = null;

	cursor().foreach('system', 'system', (s) => { host ??= s.hostname; });

	const name = S.backup_name(host, time(), localtime);

	return { name, size: length(data), data: b64enc(data) };
}

function m_upload_start(req, args) {
	const max = upload_max();
	const issue = S.start_issues(args, max);

	if (length(issue[0]))
		return fail(req, 'invalid', 'Cannot take this upload', issue[0], issue[1]);

	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);
	drop_upload();

	const f = open(UPLOAD, 'w', 0600);

	if (!f)
		return fail(req, 'unknown', 'cannot write the upload');

	f.close();

	const st = { kind: args.kind, state: 'receiving', size: args.size, received: 0, started: time() };

	save(STATE, st);
	return S.upload_view(st);
}

function m_upload_chunk(req, args) {
	const st = upload_state();
	const raw = type(args.data) == 'string' && length(args.data) && length(args.data) <= S.CHUNK_MAX
		? b64dec(args.data) : null;
	const bad = S.chunk_issues(st, args.offset, args.data, raw);

	if (length(bad))
		return fail(req, bad.upload ? 'conflict' : 'invalid', 'Bad upload chunk', bad,
			st ? { received: st.received } : null);

	const f = open(UPLOAD, 'a', 0600);

	if (!f || f.write(raw) != length(raw)) {
		f?.close();
		drop_upload();
		return fail(req, 'unknown', 'The router ran out of memory for the upload');
	}

	f.close();
	st.received += length(raw);

	if (st.received == st.size) {
		st.state = 'complete';

		if (st.kind == 'backup' && !S.is_gzip(readfile(UPLOAD, 2))) {
			drop_upload();
			return fail(req, 'invalid', 'Not a backup archive', { data: 'bad-value' });
		}

		const sum = run(`sha256sum ${S.sh_quote(UPLOAD)}`)[0];
		const m = match(sum ?? '', /^([0-9a-f]{64})/);

		if (m)
			st.sha256 = m[1];
	}

	save(STATE, st);
	return S.upload_view(st);
}

function m_upload_cancel(req) {
	drop_upload();
	return view_status();
}

function complete_firmware(req) {
	const st = upload_state();

	if (st?.kind != 'firmware' || st.state != 'complete') {
		fail(req, 'conflict', 'No firmware image uploaded', { upload: 'none' });
		return null;
	}

	return st;
}

function m_firmware_check(req) {
	const st = complete_firmware(req);

	if (!st)
		return;

	const r = run(`${SYSUPGRADE} -T ${S.sh_quote(UPLOAD)} 2>&1`);

	st.check = S.check_result(r[0], r[1]);
	save(STATE, st);

	return S.upload_view(st);
}

function m_sysupgrade(req, args) {
	// `wipe`, not `keep`: rpcd turns a left-out bool into false, which must mean "keep settings".
	const wipe = args.wipe === true;

	const st = complete_firmware(req);

	if (!st)
		return;

	if (!st.check?.ok)
		return fail(req, 'conflict', 'Check the image first', { check: st.check ? 'rejected' : 'required' });

	st.state = 'flashing';
	save(STATE, st);

	// Detached: the reply goes out, then sysupgrade hands over to procd and the router restarts.
	system(`(sleep 3; exec ${SYSUPGRADE}${wipe ? ' -n' : ''} ${S.sh_quote(UPLOAD)}) </dev/null >/dev/null 2>&1 &`);

	return S.upload_view(st);
}

function m_set_schedule(req, args) {
	const bad = S.schedule_issues(args);

	if (length(bad))
		return fail(req, 'invalid', 'Bad reboot schedule', bad);

	const c = cursor();

	if (c.get('orbo', 'reboot') != 'reboot')
		c.set('orbo', 'reboot', 'reboot');

	c.set('orbo', 'reboot', 'enabled', args.enabled ? '1' : '0');
	c.set('orbo', 'reboot', 'day', args.day);
	c.set('orbo', 'reboot', 'time', args.time);

	if (!c.commit('orbo'))
		return fail(req, 'unknown', 'cannot save /etc/config/orbo');

	const s = S.schedule({ enabled: args.enabled ? '1' : '0', day: args.day, time: args.time });
	const text = readfile(CRONTAB);
	const next = S.crontab_merge(text, S.cron_line(s));

	if (next != (text ?? '')) {
		mkdir('/etc/crontabs', 0755);

		if (!write_text(CRONTAB, next))
			return fail(req, 'unknown', `cannot write ${CRONTAB}`);

		// busybox crond re-reads the crontabs listed in cron.update within a minute.
		const f = open(`${replace(CRONTAB, /\/[^\/]*$/, '')}/cron.update`, 'a', 0600);

		if (f) {
			f.write('root\n');
			f.close();
		}

		if (s.enabled)
			system('pidof crond >/dev/null || /etc/init.d/cron start >/dev/null 2>&1');
	}

	return schedule_view(s);
}

/* quick toggles (#204) */

// The dashboard's quick toggles are a UI preference, not a network change: written directly
// (like `setSchedule`), not through safe apply.
function m_set_quick(req, args) {
	const bad = S.quick_issues(args.quick);

	if (length(bad))
		return fail(req, 'invalid', 'Bad quick toggles', bad);

	const c = cursor();

	if (c.get('orbo', 'main') != 'orbo')
		c.set('orbo', 'main', 'orbo');

	c.set('orbo', 'main', 'quick', length(args.quick) ? args.quick : [S.QUICK_NONE]);

	if (!c.commit('orbo'))
		return fail(req, 'unknown', 'cannot save /etc/config/orbo');

	return { quick: args.quick };
}

function m_restart_wifi(req) {
	system('(sleep 1; /sbin/wifi down; /sbin/wifi up) </dev/null >/dev/null 2>&1 &');
	return { restarting: true };
}

function m_factory_reset(req, args) {
	if (args.confirm != 'factory-reset')
		return fail(req, 'invalid', 'Confirm with "factory-reset"', { confirm: 'required' });

	system('(sleep 3; /sbin/firstboot -y; /sbin/reboot) </dev/null >/dev/null 2>&1 &');
	return { resetting: true };
}

return {
	'orbo.system': {
		status: { args: {}, call: guard(m_status) },
		backup: { args: {}, call: guard(m_backup) },
		uploadStart: { args: { kind: '', size: 0 }, call: guard(m_upload_start) },
		uploadChunk: { args: { offset: 0, data: '' }, call: guard(m_upload_chunk) },
		uploadCancel: { args: {}, call: guard(m_upload_cancel) },
		firmwareCheck: { args: {}, call: guard(m_firmware_check) },
		sysupgrade: { args: { wipe: false }, call: guard(m_sysupgrade) },
		setSchedule: { args: { enabled: false, day: '', time: '' }, call: guard(m_set_schedule) },
		setQuick: { args: { quick: [] }, call: guard(m_set_quick) },
		restartWifi: { args: {}, call: guard(m_restart_wifi) },
		factoryReset: { args: { confirm: '' }, call: guard(m_factory_reset) },
	},
};
