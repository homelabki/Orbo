// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic for automatic configuration backups (#255, docs/api.md › orbo.backup): settings and
// their validation, the crontab line, the history index (ids, de-duplication, size cap), where the
// history lives (flash or a USB drive), remote copies (WebDAV with uclient-fetch, SMB with
// mount.cifs, SFTP with OpenSSH's sftp; optional ccrypt encryption) and the comparison of two
// configurations. No file or process access here: router/ucode/orbo-backup.uc (the rpcd plugin) and
// router/libexec/orbo-backup (cron, the safe-apply hook) do that.

'use strict';

/** The history on flash. Not under /etc/orbo/ (a conffile directory): `sysupgrade -b` would put
 *  every earlier backup into each new one. */
const FLASH_DIR = '/etc/orbo-backups';
/** The history's folder on a USB drive (at the drive's mount point). */
const USB_SUB = 'orbo-backups';
/** Working files (RAM). */
const TMP = '/tmp/orbo/backup';
/** Remote password and encryption passphrase (0600, never in UCI, which the UI can read). */
const SECRETS = '/etc/orbo/backup.json';
/** SFTP key pair, created when SFTP is chosen. */
const SFTP_KEY = '/etc/orbo/backup_ed25519';
const SFTP_KNOWN_HOSTS = '/etc/orbo/backup_known_hosts';

/** Flash cap, KiB: default and the values allowed. */
const LOCAL_MAX_DEFAULT = 256;
const LOCAL_MAX_MIN = 64;
const LOCAL_MAX_MAX = 1024;
/** Copies kept at most on flash and on a USB drive. */
const FLASH_ENTRIES = 40;
const USB_ENTRIES = 200;
/** Bytes kept at most on a USB drive. */
const USB_MAX = 32 * 1024 * 1024;
/** A copy is not written to flash when less than this would stay free. */
const FLASH_FREE_MIN = 1024 * 1024;
/** Remote copies kept (older ones Orbo sent are deleted). */
const REMOTE_KEEP_DEFAULT = 10;
const REMOTE_KEEP_MAX = 100;
/** Option changes returned by a comparison at most. */
const COMPARE_MAX = 400;

const DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const SCHEDULES = ['off', 'daily', 'weekly'];
const REMOTES = ['none', 'webdav', 'smb', 'sftp'];
const REASONS = ['scheduled', 'manual', 'apply'];
const TIME = /^([01][0-9]|2[0-3]):[0-5][0-9]$/;
const ID = /^[0-9]{8}-[0-9]{6}(-[0-9]{1,2})?$/;

const CRON_TAG = '# orbo-backup';
const CLI = '/usr/libexec/orbo-backup';

/** Tools the remote copies need (optional packages, installed from the Packages flow, #210). */
const TOOLS = {
	fetch: '/bin/uclient-fetch',
	ccrypt: '/usr/bin/ccrypt',
	cifs: '/usr/sbin/mount.cifs',
	sftp: '/usr/bin/sftp',
	ssh: '/usr/libexec/ssh-openssh',
	keygen: '/usr/bin/ssh-keygen',
};

/* ── settings ────────────────────────────────────────────────────────── */

function int_in(v, lo, hi, dflt) {
	const n = match(`${v ?? ''}`, /^[0-9]+$/) ? +v : null;

	return n != null && n >= lo && n <= hi ? n : dflt;
}

/** `orbo.backup` (UCI section) → settings, with defaults for missing options. */
function settings(sec) {
	sec ??= {};

	return {
		schedule: index(SCHEDULES, sec.schedule) >= 0 ? sec.schedule : 'weekly',
		day: index(DAYS, sec.day) >= 0 ? sec.day : 'sun',
		time: match(sec.time ?? '', TIME) ? sec.time : '03:30',
		before_apply: sec.before_apply != '0',
		usb: sec.usb != '0',
		local_max: int_in(sec.local_max, LOCAL_MAX_MIN, LOCAL_MAX_MAX, LOCAL_MAX_DEFAULT),
		remote: {
			type: index(REMOTES, sec.remote) >= 0 ? sec.remote : 'none',
			url: type(sec.remote_url) == 'string' ? sec.remote_url : '',
			user: type(sec.remote_user) == 'string' ? sec.remote_user : '',
			keep: int_in(sec.remote_keep, 1, REMOTE_KEEP_MAX, REMOTE_KEEP_DEFAULT),
			encrypt: sec.encrypt == '1',
		},
	};
}

/** The UCI options of settings `s` (section `backup`, type `backup`). */
function uci_values(s) {
	return {
		schedule: s.schedule,
		day: s.day,
		time: s.time,
		before_apply: s.before_apply ? '1' : '0',
		usb: s.usb ? '1' : '0',
		local_max: `${s.local_max}`,
		remote: s.remote.type,
		remote_url: s.remote.url,
		remote_user: s.remote.user,
		remote_keep: `${s.remote.keep}`,
		encrypt: s.remote.encrypt ? '1' : '0',
	};
}

/** No whitespace, quotes or control characters: these strings end up in command lines (quoted). */
function plain(s, max) {
	return type(s) == 'string' && length(s) <= max && !match(s, /[[:cntrl:][:space:]"'`\\]/);
}

/**
 * A remote URL → { kind, ... } or null:
 * webdav: { base } (http(s)://host[:port]/path, ending with "/");
 * smb: { unc: "//host/share", dir } (//host/share[/dir] or smb://host/share[/dir]);
 * sftp: { user?, host, port, dir } (sftp://[user@]host[:port][/dir]).
 */
function parse_remote(kind, url) {
	if (!plain(url, 300))
		return null;

	if (kind == 'webdav') {
		if (!match(url, /^https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?(\/[^?#]*)?$/) &&
		    !match(url, /^https?:\/\/\[[0-9A-Fa-f:.]+\](:[0-9]{1,5})?(\/[^?#]*)?$/))
			return null;

		const m = match(url, /^https?:\/\/[^\/]+$/);

		return { base: m ? `${url}/` : (substr(url, -1) == '/' ? url : `${url}/`) };
	}

	if (kind == 'smb') {
		const m = match(url, /^(smb:)?\/\/([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])\/([^\/]+)(\/.*)?$/);

		if (!m)
			return null;

		return { unc: `//${m[2]}/${m[3]}`, dir: replace(m[4] ?? '', /^\/+|\/+$/g, '') };
	}

	if (kind == 'sftp') {
		const m = match(url, /^sftp:\/\/(([^@\/:]+)@)?([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(:([0-9]{1,5}))?(\/.*)?$/);

		if (!m)
			return null;

		const port = m[5] ? +m[5] : 22;

		if (port < 1 || port > 65535)
			return null;

		const out = { host: replace(m[3], /^\[|\]$/g, ''), port, dir: replace(m[6] ?? '', /^\/|\/+$/g, '') };

		if (m[2])
			out.user = m[2];

		return out;
	}

	return null;
}

/**
 * Problems with `configure` arguments: { field: code }, empty when fine. Field keys are those of
 * the arguments (`remote.url`, …). `secrets` says which secrets are already saved.
 */
function settings_issues(a, secrets) {
	const out = {};

	if (index(SCHEDULES, a.schedule) < 0)
		out.schedule = 'bad-value';

	if (index(DAYS, a.day) < 0)
		out.day = 'bad-value';

	if (type(a.time) != 'string' || !match(a.time, TIME))
		out.time = 'bad-value';

	if (type(a.before_apply) != 'bool')
		out.before_apply = 'required';

	if (type(a.usb) != 'bool')
		out.usb = 'required';

	if (type(a.local_max) != 'int' || a.local_max < LOCAL_MAX_MIN || a.local_max > LOCAL_MAX_MAX)
		out.local_max = 'out-of-range';

	const r = a.remote;

	if (type(r) != 'object') {
		out.remote = 'required';
		return out;
	}

	if (index(REMOTES, r.type) < 0) {
		out['remote.type'] = 'bad-value';
		return out;
	}

	if (r.keep != null && (type(r.keep) != 'int' || r.keep < 1 || r.keep > REMOTE_KEEP_MAX))
		out['remote.keep'] = 'out-of-range';

	if (r.type == 'none')
		return out;

	if (type(r.url) != 'string' || !length(r.url))
		out['remote.url'] = 'required';
	else if (!parse_remote(r.type, r.url))
		out['remote.url'] = 'bad-value';

	if (r.user != null && r.user != '' && !plain(r.user, 64))
		out['remote.user'] = 'bad-value';
	else if (r.type == 'sftp' && !length(r.user ?? '') && !parse_remote('sftp', r.url ?? '')?.user)
		out['remote.user'] = 'required';

	if (r.password != null && (type(r.password) != 'string' || length(r.password) > 128 || match(r.password, /[[:cntrl:]]/)))
		out['remote.password'] = 'bad-value';

	if (r.type == 'smb' && !length(r.user ?? ''))
		out['remote.user'] = 'required';

	if (type(r.encrypt) != 'bool')
		out['remote.encrypt'] = 'required';
	else if (r.encrypt) {
		const p = r.passphrase;

		if (p != null && p != '' && (type(p) != 'string' || length(p) < 8 || length(p) > 128 || match(p, /[[:cntrl:]]/)))
			out['remote.passphrase'] = type(p) == 'string' && length(p) < 8 ? 'too-short' : 'bad-value';
		else if ((p == null || p == '') && !secrets?.passphrase)
			out['remote.passphrase'] = 'required';
	}

	return out;
}

/** Settings from valid `configure` arguments. */
function settings_of(a) {
	const r = a.remote;
	const none = r.type == 'none';

	return {
		schedule: a.schedule,
		day: a.day,
		time: a.time,
		before_apply: a.before_apply,
		usb: a.usb,
		local_max: a.local_max,
		remote: {
			type: r.type,
			url: none ? '' : r.url,
			user: none ? '' : (r.user ?? ''),
			keep: r.keep ?? REMOTE_KEEP_DEFAULT,
			encrypt: !none && r.encrypt,
		},
	};
}

/**
 * The secrets to save: `old` with the new password and passphrase. An empty or missing value keeps
 * the saved one; `remote.type: "none"` drops both; encryption off drops the passphrase.
 */
function secrets_of(old, a) {
	const r = a.remote;
	const out = {};

	if (r.type == 'none')
		return out;

	const pw = (type(r.password) == 'string' && length(r.password)) ? r.password : old?.password;

	if (pw != null && r.clear_password !== true)
		out.password = pw;

	if (r.encrypt) {
		const pp = (type(r.passphrase) == 'string' && length(r.passphrase)) ? r.passphrase : old?.passphrase;

		if (pp != null)
			out.passphrase = pp;
	}

	return out;
}

/* ── crontab ─────────────────────────────────────────────────────────── */

/** The crontab line for settings `s`, or null when the schedule is off. */
function cron_line(s) {
	if (s.schedule == 'off')
		return null;

	const hm = split(s.time, ':');
	const dow = s.schedule == 'daily' ? '*' : `${index(DAYS, s.day)}`;

	return `${+hm[1]} ${+hm[0]} * * ${dow} ${CLI} take scheduled ${CRON_TAG}`;
}

/** `text` (a crontab) with the backup line replaced by `line` (or removed when null). */
function crontab_merge(text, line) {
	const keep = [];

	for (let l in split(text ?? '', '\n'))
		if (index(l, CRON_TAG) < 0)
			push(keep, l);

	while (length(keep) && keep[-1] == '')
		pop(keep);

	if (line != null)
		push(keep, line);

	return length(keep) ? join('\n', keep) + '\n' : '';
}

/** The reboot-style schedule of orbo.system's next_run for settings `s`. */
function run_schedule(s) {
	return { enabled: s.schedule != 'off', day: s.schedule == 'daily' ? 'daily' : s.day, time: s.time };
}

/* ── history ─────────────────────────────────────────────────────────── */

/** `md5sum /etc/config/*` output → { config: md5 }. */
function manifest(md5sum_out) {
	const out = {};

	for (let l in split(md5sum_out ?? '', '\n')) {
		const m = match(trim(l), /^([0-9a-f]{32})[ \t]+\*?(.*\/)?([A-Za-z0-9_.-]+)$/);

		if (m)
			out[m[3]] = m[1];
	}

	return out;
}

function same_manifest(a, b) {
	if (type(a) != 'object' || type(b) != 'object' || length(a) != length(b))
		return false;

	for (let k, v in a)
		if (b[k] != v)
			return false;

	return true;
}

/**
 * Whether a new copy can be skipped: the newest copy has the same configuration and is at least
 * as complete (a full `sysupgrade -b` archive is not replaced by a config-only one, but a full one
 * is still taken after a config-only one).
 */
function unchanged(newest, files, full) {
	return newest != null && same_manifest(newest.files, files) && (newest.full || !full);
}

/** A new id from the local time `t` (localtime()), unique among `ids`. */
function new_id(t, ids) {
	const base = sprintf('%04d%02d%02d-%02d%02d%02d', t.year, t.mon, t.mday, t.hour, t.min, t.sec);
	let id = base;

	for (let n = 1; index(ids, id) >= 0 && n < 100; n++)
		id = `${base}-${n}`;

	return id;
}

function valid_id(id) {
	return type(id) == 'string' && !!match(id, ID);
}

/** An index file's entries (oldest first), dropping anything malformed. */
function entries_of(index_) {
	const out = [];

	for (let e in (type(index_?.entries) == 'array' ? index_.entries : []))
		if (type(e) == 'object' && valid_id(e.id) && type(e.time) == 'int' && type(e.size) == 'int' &&
		    index(REASONS, e.reason) >= 0)
			push(out, e);

	return out;
}

/**
 * Splits `entries` (oldest first) into [keep, drop] so that at most `max_entries` stay and their
 * sizes add up to at most `max_bytes`; the newest copy always stays.
 */
function prune(entries, max_bytes, max_entries) {
	const keep = [], drop = [];
	let total = 0;

	for (let i = length(entries) - 1; i >= 0; i--) {
		const e = entries[i];

		if (!length(keep) || (length(keep) < max_entries && total + e.size <= max_bytes)) {
			unshift(keep, e);
			total += e.size;
		}
		else
			unshift(drop, e);
	}

	return [keep, drop];
}

/** Archive file name of an entry in its folder. */
function file_of(e) {
	return `${e.id}.tar.gz`;
}

/** /proc/mounts → the mount point of a USB drive Orbo can write to (`/dev/sd*` under /mnt), or null. */
function usb_mount(mounts_text) {
	for (let line in split(mounts_text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) < 4 || !match(f[0], /^\/dev\/sd[a-z]+[0-9]*$/))
			continue;

		const mp = replace(f[1], /\\([0-7]{3})/g, (m, o) => chr(int(o, 8)));

		if (index(mp, '/mnt/') == 0 && index(split(f[3], ','), 'rw') >= 0)
			return mp;
	}

	return null;
}

/** `df -kP <path>` → free bytes, or null. */
function df_free(text) {
	const lines = filter(split(trim(text ?? ''), '\n'), (l) => length(l));

	if (length(lines) < 2)
		return null;

	const f = split(trim(lines[-1]), /[ \t]+/);

	return length(f) >= 4 && match(f[3], /^[0-9]+$/) ? +f[3] * 1024 : null;
}

/** Caps for the history at `where` ('flash' or 'usb'). */
function caps(s, where) {
	return where == 'usb'
		? { bytes: USB_MAX, entries: USB_ENTRIES }
		: { bytes: s.local_max * 1024, entries: FLASH_ENTRIES };
}

/** An entry for the UI. */
function entry_view(e, where) {
	const out = { id: e.id, time: e.time, reason: e.reason, size: e.size, full: !!e.full, where, configs: length(keys(e.files ?? {})) };

	if (type(e.label) == 'string' && length(e.label))
		out.label = e.label;

	return out;
}

/** Both histories for the UI, newest first. */
function list_view(flash, usb) {
	const out = [];

	for (let e in flash ?? [])
		push(out, entry_view(e, 'flash'));

	for (let e in usb ?? [])
		push(out, entry_view(e, 'usb'));

	return sort(out, (a, b) => b.time - a.time || (b.id > a.id ? 1 : (b.id < a.id ? -1 : 0)));
}

/** A label from the safe-apply change labels, at most 120 characters. */
function label_of(text) {
	if (type(text) != 'string')
		return null;

	text = trim(replace(text, /[[:cntrl:]]/g, ' '));

	return length(text) ? substr(text, 0, 120) : null;
}

/* ── remote copies ───────────────────────────────────────────────────── */

function sh_quote(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
}

/** The remote file name: backup-<host>-<YYYY-MM-DD-HHMM>.tar.gz, `.cpt` when encrypted. */
function remote_name(hostname, t, encrypted) {
	const host = replace(hostname ?? 'openwrt', /[^A-Za-z0-9._-]/g, '-') || 'openwrt';

	return sprintf('backup-%s-%04d-%02d-%02d-%02d%02d.tar.gz%s', host, t.year, t.mon, t.mday, t.hour, t.min,
		encrypted ? '.cpt' : '');
}

/** Whether a name is one Orbo sent (only those are deleted when pruning the remote). */
function own_remote_name(n) {
	return type(n) == 'string' && !!match(n, /^backup-[A-Za-z0-9._-]+-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}\.tar\.gz(\.cpt)?$/);
}

/** uclient-fetch for a WebDAV request on `url`; `method` PUT (with `file`) or DELETE; Basic auth. */
function webdav_cmd(method, url, file, user, password) {
	let cmd = `${TOOLS.fetch} -O /dev/null -T 30 --method=${method}`;

	if (file != null)
		cmd += ` --body-file=${sh_quote(file)}`;

	// Basic authentication sent with the request: on a 401, uclient-fetch would not send the body again.
	if (length(user ?? ''))
		cmd += ` --header=${sh_quote(`Authorization: Basic ${b64enc(`${user}:${password ?? ''}`)}`)}`;

	return `${cmd} ${sh_quote(url)} 2>&1`;
}

/**
 * uclient-fetch's output and exit code → { ok, error? }. It treats only 200 and 204 as success
 * and exits 8 with "HTTP error 201" for the 201 Created most WebDAV servers answer to a new file.
 */
function fetch_result(out, rc) {
	if (rc == 0)
		return { ok: true };

	const m = match(out ?? '', /HTTP error ([0-9]{3})/);

	if (rc == 8 && m && (m[1] == '201' || m[1] == '204'))
		return { ok: true };

	if (m)
		return { ok: false, error: `HTTP ${m[1]}`, status: +m[1] };

	const lines = filter(split(trim(out ?? ''), '\n'), (l) => length(trim(l)));

	return { ok: false, error: length(lines) ? substr(trim(lines[-1]), 0, 200) : `exit code ${rc}` };
}

/** The mount.cifs credentials file (0600). */
function cifs_credentials(user, password) {
	return `username=${user}\npassword=${password ?? ''}\n`;
}

/** sftp batch: create the folder (errors ignored), send `file` as `name`, delete `drop`. */
function sftp_batch(dir, file, name, drop) {
	const path = (n) => length(dir) ? `"${dir}/${n}"` : `"${n}"`;
	const out = [];

	if (length(dir))
		push(out, `-mkdir "${dir}"`);

	push(out, `put "${file}" ${path(name)}`);

	for (let n in drop ?? [])
		push(out, `-rm ${path(n)}`);

	return join('\n', out) + '\n';
}

/** The sftp command for a parsed remote `r` and user. */
function sftp_cmd(r, user, batch) {
	return `${TOOLS.sftp} -b ${sh_quote(batch)} -S ${TOOLS.ssh} -i ${SFTP_KEY} -P ${r.port}` +
		` -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=${SFTP_KNOWN_HOSTS}` +
		` -o ConnectTimeout=20 ${sh_quote(`${user}@${r.host}`)} 2>&1`;
}

/** Names to delete after `name` was sent: Orbo's oldest beyond `keep`. Returns [kept, drop]. */
function remote_rotate(sent, name, keep) {
	const list = filter(sent ?? [], (n) => own_remote_name(n) && n != name);

	push(list, name);

	const drop = length(list) > keep ? slice(list, 0, length(list) - keep) : [];

	return [slice(list, length(drop)), drop];
}

/* ── comparing two configurations ────────────────────────────────────── */

/** Options whose values are not shown (passwords, keys): only that they changed. */
const SECRET = /(^|_)(key|password|passwd|secret|psk|passphrase|hash|token|private_key|preshared_key)$/;
const HIDDEN = '(hidden)';

function show(option, v) {
	return match(option, SECRET) ? HIDDEN : v;
}

/** Sections of a config (uci get_all) keyed by a stable name: its name, or `@type[n]` when anonymous. */
function keyed_sections(cfg) {
	let list = [];

	for (let name, s in cfg ?? {})
		if (type(s) == 'object')
			push(list, s);

	list = sort(list, (a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

	const out = {}, order = [], count = {};

	for (let s in list) {
		const t = s['.type'] ?? '';
		let k;

		if (s['.anonymous']) {
			const n = count[t] ?? 0;

			count[t] = n + 1;
			k = `@${t}[${n}]`;
		}
		else
			k = s['.name'];

		out[k] = s;
		push(order, k);
	}

	return { sections: out, order };
}

function same(a, b) {
	return sprintf('%J', a) == sprintf('%J', b);
}

/**
 * What changed in one config from `a` (before) to `b` (after), both uci get_all objects (null when
 * the file is missing). Each change: { section, type, change: added|removed|changed, option?,
 * before?, after? }; a section added or removed is one change without `option`.
 */
function diff_config(a, b) {
	const A = keyed_sections(a), B = keyed_sections(b), out = [];

	for (let k in A.order)
		if (B.sections[k] == null)
			push(out, { section: k, type: A.sections[k]['.type'], change: 'removed' });

	for (let k in B.order) {
		const sb = B.sections[k], sa = A.sections[k];

		if (sa == null) {
			push(out, { section: k, type: sb['.type'], change: 'added' });
			continue;
		}

		if (sa['.type'] != sb['.type']) {
			push(out, { section: k, type: sb['.type'], change: 'changed', option: '.type', before: sa['.type'], after: sb['.type'] });
			continue;
		}

		const opts = [];

		for (let o in keys(sa))
			if (substr(o, 0, 1) != '.' && !(o in opts))
				push(opts, o);

		for (let o in keys(sb))
			if (substr(o, 0, 1) != '.' && !(o in opts))
				push(opts, o);

		for (let o in opts) {
			const va = sa[o], vb = sb[o];

			if (va == null)
				push(out, { section: k, type: sb['.type'], option: o, change: 'added', after: show(o, vb) });
			else if (vb == null)
				push(out, { section: k, type: sb['.type'], option: o, change: 'removed', before: show(o, va) });
			else if (!same(va, vb))
				push(out, { section: k, type: sb['.type'], option: o, change: 'changed', before: show(o, va), after: show(o, vb) });
		}
	}

	return out;
}

/** Configs whose file differs between two manifests ({ config: md5 }), sorted. */
function changed_configs(a, b) {
	const out = [];

	for (let k, v in a ?? {})
		if ((b ?? {})[k] != v)
			push(out, k);

	for (let k in keys(b ?? {}))
		if ((a ?? {})[k] == null && !(k in out))
			push(out, k);

	return sort(out);
}

/**
 * The comparison for the UI: `files` { config: [before, after] } (uci get_all objects, null when
 * missing) → { configs: [{ config, change: added|removed|changed, changes: [...] }], truncated }.
 * Changes past COMPARE_MAX are dropped (`truncated: true`).
 */
function compare_view(files) {
	const out = [];
	let n = 0, truncated = false;

	for (let name in sort(keys(files))) {
		const pair = files[name];
		const change = pair[0] == null ? 'added' : (pair[1] == null ? 'removed' : 'changed');
		let changes = diff_config(pair[0], pair[1]);

		if (change == 'changed' && !length(changes))
			continue;	// same content, other formatting (comments, order of options)

		if (n + length(changes) > COMPARE_MAX) {
			changes = slice(changes, 0, COMPARE_MAX - n);
			truncated = true;
		}

		n += length(changes);
		push(out, { config: name, change, changes });

		if (truncated)
			break;
	}

	return { configs: out, truncated };
}

/** `tar -t` output → the config names under etc/config/ with their paths: { name: path }. */
function archive_configs(listing) {
	const out = {};

	for (let line in split(listing ?? '', '\n')) {
		let p = trim(line);

		if (substr(p, 0, 2) == './')
			p = substr(p, 2);

		const m = match(p, /^etc\/config\/([A-Za-z0-9_.-]+)$/);

		if (m && out[m[1]] == null)
			out[m[1]] = trim(line);
	}

	return out;
}

export {
	FLASH_DIR, USB_SUB, TMP, SECRETS, SFTP_KEY, SFTP_KNOWN_HOSTS, LOCAL_MAX_DEFAULT, LOCAL_MAX_MIN,
	LOCAL_MAX_MAX, FLASH_ENTRIES, USB_ENTRIES, USB_MAX, FLASH_FREE_MIN, REMOTE_KEEP_DEFAULT,
	REMOTE_KEEP_MAX, COMPARE_MAX, DAYS, SCHEDULES, REMOTES, REASONS, CRON_TAG, CLI, TOOLS, HIDDEN,
	settings, uci_values, parse_remote, settings_issues, settings_of, secrets_of, cron_line,
	crontab_merge, run_schedule, manifest, same_manifest, unchanged, new_id, valid_id, entries_of,
	prune, file_of, usb_mount, df_free, caps, entry_view, list_view, label_of, sh_quote, remote_name,
	own_remote_name, webdav_cmd, fetch_result, cifs_credentials, sftp_batch, sftp_cmd, remote_rotate,
	diff_config, changed_configs, compare_view, archive_configs
};
