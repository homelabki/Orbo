// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.backup`, automatic configuration backups (#255,
// docs/api.md › orbo.backup).
//
// No daemon: busybox crond runs `/usr/libexec/orbo-backup take scheduled` (the `# orbo-backup` line
// `configure` writes), orbo.apply runs `orbo-backup take apply` just before each safe apply, and
// this plugin runs it for "Back up now" (`take`), `remove` and after `configure` (`prune`), so one
// program writes the history. This plugin reads it (`status`, `download`, `compare`) and restores a
// copy by handing its archive to `orbo.wizard restore`, which stages it through safe apply like an
// uploaded backup. Settings are written directly to `orbo.backup` (like the reboot schedule: not a
// network change); the remote password and the passphrase go to /etc/orbo/backup.json (0600), never
// to UCI, which the UI can read.

'use strict';

import { readfile, open, rename, mkdir, unlink, stat, access, writefile } from 'fs';
import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as B from 'orbo.backup';
import * as S from 'orbo.system';

const FLASH = getenv('ORBO_BACKUP_DIR') ?? B.FLASH_DIR;
const TMP = getenv('ORBO_BACKUP_TMP') ?? B.TMP;
const CLI = getenv('ORBO_BACKUP_CLI') ?? B.CLI;
const CRONTAB = getenv('ORBO_CRONTAB') ?? '/etc/crontabs/root';
const SECRETS = getenv('ORBO_BACKUP_SECRETS') ?? B.SECRETS;
/** Same limit as an uploaded backup (orbo.wizard restore). */
const RESTORE_MAX = 512 * 1024;

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'timeout': UBUS_STATUS_TIMEOUT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (as in orbo-wizard.uc) ─────────────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout).
	}
}

function fail(ctx, kind, message, fields, params) {
	const error = { kind, message };

	if (fields && length(fields))
		error.fields = fields;

	if (params)
		error.params = params;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

function report(ctx, e) {
	warn(`orbo.backup: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
	fail(ctx, 'unknown', `${e}`);
}

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		try {
			fn(ctx, req.args ?? {});
		}
		catch (e) {
			report(ctx, e);
		}

		return ctx.done ? null : req.defer();
	};
}

/* ── files and commands ──────────────────────────────────────────────── */

function load(path) {
	try {
		return json(readfile(path) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function write_private(path, text) {
	const tmp = `${path}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(text);
	f.close();

	return rename(tmp, path);
}

function run(cmd) {
	const p = fs.popen(cmd, 'r');

	if (!p)
		return ['', -1];

	const out = p.read('all') ?? '';

	return [out, p.close()];
}

/** Runs the backup program and returns its JSON answer. */
function cli(args) {
	const r = run(`${CLI} ${args} 2>/dev/null`);

	try {
		const v = json(r[0]);

		return type(v) == 'object' ? v : { error: { kind: 'unknown', message: 'no answer' } };
	}
	catch (e) {
		return { error: { kind: 'unknown', message: `orbo-backup failed (${r[1]})` } };
	}
}

function settings() {
	return B.settings(cursor().get_all('orbo', 'backup'));
}

function secrets() {
	const s = load(SECRETS);

	return type(s) == 'object' ? s : {};
}

function usb_mount() {
	return B.usb_mount(readfile('/proc/mounts'));
}

/** Both histories: [{ where, dir, entries }] (USB only when a drive is mounted). */
function locations() {
	const out = [{ where: 'flash', dir: FLASH, entries: B.entries_of(load(`${FLASH}/index.json`)) }];
	const m = usb_mount();

	if (m)
		push(out, { where: 'usb', dir: `${m}/${B.USB_SUB}`, entries: B.entries_of(load(`${m}/${B.USB_SUB}/index.json`)) });

	return out;
}

function find(id) {
	if (!B.valid_id(id))
		return null;

	for (let l in locations())
		for (let e in l.entries)
			if (e.id == id)
				return { ...l, entry: e, file: `${l.dir}/${B.file_of(e)}` };

	return null;
}

function free_of(dir) {
	return B.df_free(run(`df -kP ${B.sh_quote(dir)} 2>/dev/null`)[0]);
}

function used(entries) {
	let n = 0;

	for (let e in entries)
		n += e.size;

	return n;
}

function hostname() {
	let host = null;

	cursor().foreach('system', 'system', (s) => { host ??= s.hostname; });
	return host;
}

function status() {
	const s = settings(), sec = secrets(), st = load(`${FLASH}/state.json`) ?? {};
	const locs = locations();
	const out = {
		settings: {
			...s,
			remote: { ...s.remote, password_set: length(sec.password ?? '') > 0, passphrase_set: length(sec.passphrase ?? '') > 0 },
		},
		where: s.usb && length(locs) > 1 ? 'usb' : 'flash',
		flash: { used: used(locs[0].entries), max: s.local_max * 1024, free: free_of(stat(FLASH) ? FLASH : '/overlay') },
		usb: null,
		tools: {
			ccrypt: !!access(B.TOOLS.ccrypt),
			cifs: !!access(B.TOOLS.cifs),
			sftp: !!access(B.TOOLS.sftp) && !!access(B.TOOLS.ssh) && !!access(B.TOOLS.keygen),
		},
		sftp_key: null,
		last: type(st.last) == 'object' ? st.last : null,
		remote_last: type(st.remote) == 'object' ? st.remote : null,
		next: S.next_run(B.run_schedule(s), time(), localtime, timelocal),
		backups: B.list_view(locs[0].entries, locs[1]?.entries),
	};

	if (length(locs) > 1)
		out.usb = { mount: replace(locs[1].dir, /\/[^\/]+$/, ''), used: used(locs[1].entries), max: B.USB_MAX, free: free_of(replace(locs[1].dir, /\/[^\/]+$/, '')) };

	const pub = readfile(`${B.SFTP_KEY}.pub`);

	if (pub)
		out.sftp_key = trim(pub);

	return out;
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_status(ctx) {
	respond(ctx, status());
}

function write_crontab(line) {
	const text = readfile(CRONTAB);
	const next = B.crontab_merge(text, line);

	if (next == (text ?? ''))
		return true;

	mkdir(replace(CRONTAB, /\/[^\/]*$/, ''), 0755);

	if (!write_private(`${CRONTAB}`, next))
		return false;

	// busybox crond re-reads the crontabs listed in cron.update within a minute.
	const f = open(`${replace(CRONTAB, /\/[^\/]*$/, '')}/cron.update`, 'a', 0600);

	if (f) {
		f.write('root\n');
		f.close();
	}

	if (line != null)
		system('pidof crond >/dev/null || /etc/init.d/cron start >/dev/null 2>&1');

	return true;
}

function m_configure(ctx, args) {
	const old = secrets();
	const bad = B.settings_issues(args, old);

	if (length(bad))
		return fail(ctx, 'invalid', 'Bad backup settings', bad);

	const s = B.settings_of(args);
	const c = cursor();

	if (c.get('orbo', 'backup') != 'backup')
		c.set('orbo', 'backup', 'backup');

	for (let k, v in B.uci_values(s))
		c.set('orbo', 'backup', k, v);

	if (!c.commit('orbo'))
		return fail(ctx, 'unknown', 'cannot save /etc/config/orbo');

	const sec = B.secrets_of(old, args);

	mkdir('/etc/orbo', 0700);

	if (length(sec)) {
		if (!write_private(SECRETS, sprintf('%J', sec)))
			return fail(ctx, 'unknown', `cannot write ${SECRETS}`);
	}
	else
		unlink(SECRETS);

	if (!write_crontab(B.cron_line(s)))
		return fail(ctx, 'unknown', `cannot write ${CRONTAB}`);

	// SFTP signs in with a key of its own; its public key is shown to add on the server.
	if (s.remote.type == 'sftp' && !access(B.SFTP_KEY) && access(B.TOOLS.keygen))
		run(`${B.TOOLS.keygen} -q -t ed25519 -N '' -C ${B.sh_quote(`orbo-backup@${hostname() ?? 'openwrt'}`)} -f ${B.SFTP_KEY} 2>&1`);

	cli('prune');
	respond(ctx, status());
}

function m_take(ctx) {
	const out = cli('take manual');

	// Flash too full: `unknown` with `fields.space` (the UI's error kinds have no `no-space`).
	if (out.error?.kind == 'no-space')
		return fail(ctx, 'unknown', out.error.message, { space: 'no-space' });

	if (out.error)
		return fail(ctx, out.error.kind ?? 'unknown', out.error.message ?? 'backup failed');

	const id = out.entry?.id ?? out.id;

	// The remote copy runs detached: a slow server must not hold the reply.
	if (id && settings().remote.type != 'none')
		system(`(${CLI} push ${id}) </dev/null >/dev/null 2>&1 &`);

	const reply = { status: status() };

	if (out.entry)
		reply.entry = out.entry;

	if (out.skipped)
		reply.skipped = out.skipped;

	respond(ctx, reply);
}

function m_remove(ctx, args) {
	if (!B.valid_id(args.id))
		return fail(ctx, 'invalid', 'id required', { id: 'required' });

	const out = cli(`remove ${args.id}`);

	if (out.error)
		return fail(ctx, out.error.kind ?? 'unknown', out.error.message, out.error.kind == 'not-found' ? { id: 'not-found' } : null);

	respond(ctx, status());
}

function m_download(ctx, args) {
	const f = find(args.id);

	if (!f)
		return fail(ctx, 'not-found', 'No such backup', { id: 'not-found' });

	const data = readfile(f.file);

	if (data == null)
		return fail(ctx, 'not-found', 'The backup file is missing', { id: 'not-found' });

	if (length(data) > S.BACKUP_SEND_MAX)
		return fail(ctx, 'unknown', 'The backup is too large to download through the browser', null,
			{ size: length(data), max: S.BACKUP_SEND_MAX });

	const host = replace(hostname() ?? 'openwrt', /[^A-Za-z0-9._-]/g, '-') || 'openwrt';

	respond(ctx, { name: `backup-${host}-${f.entry.id}.tar.gz`, size: length(data), data: b64enc(data) });
}

/** The configs `names` of an archive (or of /etc/config when `file` is null), parsed by uci. */
function read_configs(file, names, dir) {
	const out = {};

	system(`rm -rf ${B.sh_quote(dir)}`);
	mkdir(dir, 0700);
	mkdir(`${dir}/.delta`, 0700);

	const paths = file ? B.archive_configs(run(`tar -tzf ${B.sh_quote(file)} 2>/dev/null`)[0]) : null;

	for (let n in names) {
		let text = null;

		if (file == null)
			text = readfile(`/etc/config/${n}`);
		else if (paths[n] != null) {
			// Extracted to stdout and written by us: no path or link from the archive is followed.
			const r = run(`tar -xzOf ${B.sh_quote(file)} ${B.sh_quote(paths[n])} 2>/dev/null`);

			text = r[1] == 0 ? r[0] : null;
		}

		if (text != null && writefile(`${dir}/${n}`, text) != null) {
			const v = cursor(dir, `${dir}/.delta`).get_all(n);

			out[n] = type(v) == 'object' ? v : {};
		}
		else
			out[n] = null;
	}

	return out;
}

function m_compare(ctx, args) {
	const a = find(args.id);

	if (!a)
		return fail(ctx, 'not-found', 'No such backup', { id: 'not-found' });

	const against = args.against ?? '';
	let b = null;

	if (against != '' && against != 'current') {
		b = find(against);

		if (!b)
			return fail(ctx, 'not-found', 'No such backup', { against: 'not-found' });
	}

	const mb = b ? b.entry.files : B.manifest(run('md5sum /etc/config/* 2>/dev/null')[0]);
	const names = B.changed_configs(a.entry.files, mb);

	mkdir('/tmp/orbo', 0700);
	mkdir(TMP, 0700);

	const before = read_configs(a.file, names, `${TMP}/cmp-a`);
	const after = read_configs(b?.file, names, `${TMP}/cmp-b`);

	system(`rm -rf ${B.sh_quote(`${TMP}/cmp-a`)} ${B.sh_quote(`${TMP}/cmp-b`)}`);

	const files = {};

	for (let n in names)
		files[n] = [before[n], after[n]];

	respond(ctx, { id: a.entry.id, against: b ? b.entry.id : 'current', ...B.compare_view(files) });
}

function m_restore(ctx, args) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	const f = find(args.id);

	if (!f)
		return fail(ctx, 'not-found', 'No such backup', { id: 'not-found' });

	const data = readfile(f.file);

	if (data == null)
		return fail(ctx, 'not-found', 'The backup file is missing', { id: 'not-found' });

	if (length(data) > RESTORE_MAX)
		return fail(ctx, 'invalid', 'Backup too large', { id: 'too-long' });

	// orbo.wizard restore stages the archive's writable configs as one change set ("Restore from
	// backup") in the caller's session; rpcd serves it from this process, so the call is deferred.
	let called = false;
	const done = (rc, out) => {
		if (called)
			return;

		called = true;

		if (rc == UBUS_STATUS_OK && type(out) == 'object' && !out.error)
			return respond(ctx, out);

		const e = out?.error;

		if (type(e) == 'object' && e.kind)
			return fail(ctx, e.kind, e.message ?? 'restore failed', e.fields?.archive ? { id: e.fields.archive } : e.fields);

		fail(ctx, 'unknown', `orbo.wizard restore failed (ubus status ${rc})`);
	};
	let d = null;

	try {
		d = bus().defer('orbo.wizard', 'restore', { archive: b64enc(data), ubus_rpc_session: ctx.sid }, done);
	}
	catch (e) {
		d = null;
	}

	if (!d && !called) {
		conn = null;
		done(UBUS_STATUS_CONNECTION_FAILED, null);
	}
}

return {
	'orbo.backup': {
		status: { args: {}, call: handler(m_status) },
		configure: {
			args: { schedule: '', day: '', time: '', before_apply: false, usb: false, local_max: 0, remote: {} },
			call: handler(m_configure),
		},
		take: { args: {}, call: handler(m_take) },
		remove: { args: { id: '' }, call: handler(m_remove) },
		download: { args: { id: '' }, call: handler(m_download) },
		compare: { args: { id: '', against: '' }, call: handler(m_compare) },
		restore: { args: { id: '' }, call: handler(m_restore) },
	},
};
