// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic for `orbo.system` (backup, restore, sysupgrade and scheduled reboot, #66): the
// reboot schedule and its crontab line, chunked uploads, the RAM limit, `sysupgrade -T` output.
// No file or process access here; router/ucode/orbo-system.uc does that.

'use strict';

/** Where uploads and backups live (RAM). */
const DIR = '/tmp/orbo/system';
const UPLOAD = `${DIR}/upload`;
const STATE = `${DIR}/upload.json`;

/** A chunk, as base64 text: keeps the JSON-RPC body far below uhttpd-mod-ubus's 64 KiB. */
const CHUNK_MAX = 48 * 1024;
/** A backup to restore, decoded (same limit as `orbo.wizard restore`). */
const BACKUP_MAX = 512 * 1024;
/** RAM left free after an upload: sysupgrade and the services still running need room. */
const RAM_HEADROOM = 16 * 1024 * 1024;
/** A backup larger than this is not sent back over ubus (1 MiB message limit, base64). */
const BACKUP_SEND_MAX = 700 * 1024;

/** Weekday names in crontab order (0 = Sunday). */
const DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];

/** What marks Orbo's line in /etc/crontabs/root. */
const CRON_TAG = '# orbo-reboot';
/** `sleep 70` and `touch /etc/banner`: the clock may jump at boot; see the OpenWrt wiki. */
const REBOOT_CMD = 'sleep 70 && touch /etc/banner && reboot';

/** `orbo.reboot` (UCI section) → { enabled, day, time }, with defaults for missing options. */
function schedule(sec) {
	sec ??= {};

	const day = index(['daily', ...DAYS], sec.day) >= 0 ? sec.day : 'sun';
	const time = match(sec.time ?? '', /^([01][0-9]|2[0-3]):[0-5][0-9]$/) ? sec.time : '04:00';

	return { enabled: sec.enabled == '1', day, time };
}

/** Problems with a schedule from the UI: { field: code }, empty when fine. */
function schedule_issues(s) {
	const out = {};

	if (type(s.enabled) != 'bool')
		out.enabled = 'required';

	if (type(s.day) != 'string' || index(['daily', ...DAYS], s.day) < 0)
		out.day = 'bad-value';

	if (type(s.time) != 'string' || !match(s.time, /^([01][0-9]|2[0-3]):[0-5][0-9]$/))
		out.time = 'bad-value';

	return out;
}

/** The crontab line for a schedule, or null when it is off. */
function cron_line(s) {
	if (!s.enabled)
		return null;

	const hm = split(s.time, ':');
	const dow = s.day == 'daily' ? '*' : `${index(DAYS, s.day)}`;

	return `${+hm[1]} ${+hm[0]} * * ${dow} ${REBOOT_CMD} ${CRON_TAG}`;
}

/** `text` (a crontab) with Orbo's reboot line replaced by `line` (or removed when null). */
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

/**
 * The next time the schedule fires after `now` (seconds), in local time, or null when off.
 * `lt` and `tl` are localtime/timelocal (passed in so tests can fix the time zone).
 */
function next_run(s, now, lt, tl) {
	if (!s.enabled)
		return null;

	const hm = split(s.time, ':');
	const want = s.day == 'daily' ? -1 : index(DAYS, s.day);
	const base = lt(now);

	for (let i = 0; i <= 7; i++) {
		const t = tl({ ...base, mday: base.mday + i, hour: +hm[0], min: +hm[1], sec: 0 });

		// ucode's wday is 1 (Monday) to 7 (Sunday); crontab's is 0 (Sunday) to 6.
		if (t > now && (want < 0 || lt(t).wday % 7 == want))
			return t;
	}

	return null;
}

/** MemAvailable from /proc/meminfo, in bytes (0 when unknown). */
function mem_available(meminfo) {
	const m = match(meminfo ?? '', /MemAvailable:[ \t]*([0-9]+) kB/);

	return m ? +m[1] * 1024 : 0;
}

/** The largest upload RAM allows right now, in bytes. */
function upload_max(meminfo) {
	const free = mem_available(meminfo) - RAM_HEADROOM;

	return free > 0 ? free : 0;
}

/** Problems with `uploadStart` arguments: [fields, params] (fields empty when fine). */
function start_issues(args, max) {
	if (args.kind != 'backup' && args.kind != 'firmware')
		return [{ kind: 'bad-value' }, null];

	if (type(args.size) != 'int' || args.size < 1)
		return [{ size: 'required' }, null];

	const limit = args.kind == 'backup' ? (max < BACKUP_MAX ? max : BACKUP_MAX) : max;

	if (args.size > limit)
		return [{ size: 'too-long' }, { max: limit }];

	return [{}, null];
}

/** Problems with one chunk against the upload state: { field: code }, empty when fine. */
function chunk_issues(st, offset, data, raw) {
	if (st == null || st.state != 'receiving')
		return { upload: 'none' };

	if (type(offset) != 'int' || offset != st.received)
		return { offset: 'bad-value' };

	if (type(data) != 'string' || !length(data))
		return { data: 'required' };

	if (length(data) > CHUNK_MAX)
		return { data: 'too-long' };

	if (raw == null)
		return { data: 'bad-value' };

	if (st.received + length(raw) > st.size)
		return { data: 'too-long' };

	return {};
}

/** True when the first bytes look like gzip (a .tar.gz backup). */
function is_gzip(head) {
	return head != null && length(head) >= 2 && ord(head, 0) == 0x1f && ord(head, 1) == 0x8b;
}

/**
 * `sysupgrade -T` output and exit code → { ok, messages }. sysupgrade prints the reasons an image
 * is refused (wrong board, bad metadata, …); its own banner lines are dropped.
 */
function check_result(out, rc) {
	const messages = [];

	for (let l in split(out ?? '', '\n')) {
		l = trim(l);

		if (l != '' && !match(l, /^(Image check|Image metadata not present|Reading partition|Saving config)/))
			push(messages, l);
	}

	return { ok: rc == 0, messages: slice(messages, 0, 20) };
}

/** The backup file name: backup-<hostname>-<YYYY-MM-DD>.tar.gz (hostname made file-safe). */
function backup_name(hostname, now, lt) {
	const t = lt(now);
	const host = replace(hostname ?? 'openwrt', /[^A-Za-z0-9._-]/g, '-') || 'openwrt';

	return sprintf('backup-%s-%04d-%02d-%02d.tar.gz', host, t.year, t.mon, t.mday);
}

/** The view of an upload state for the UI (no paths). */
function upload_view(st) {
	if (st == null)
		return null;

	const out = { kind: st.kind, state: st.state, size: st.size, received: st.received };

	if (st.sha256)
		out.sha256 = st.sha256;

	if (st.check)
		out.check = st.check;

	// firmware (#252): built by the Attended Sysupgrade server (orbo.firmware), not uploaded.
	if (st.source == 'asu')
		out.source = 'asu';

	return out;
}

/** LuCI's entry point (luci-base). uhttpd's stock `main` instance serves /www on port 80 with or
 * without it (`apk add orbo` pulls uhttpd onto a firmware built without LuCI, #201). */
const LUCI_CGI = '/www/cgi-bin/luci';

/** The first port of a uhttpd `listen_http`/`listen_https` value ("0.0.0.0:80", ["[::]:443"], "80"), or null. */
function listen_port(v) {
	for (let a in (type(v) == 'array' ? v : [v])) {
		const m = match(`${a ?? ''}`, /^(.*:)?([0-9]+)$/);
		const port = m ? +m[2] : 0;

		if (port > 0 && port < 65536)
			return port;
	}

	return null;
}

/** { installed, http_port, https_port }: LuCI's presence, and its ports read from uhttpd.main (never changed). */
function luci_view(installed, main) {
	if (!installed)
		return { installed: false, http_port: null, https_port: null };

	return { installed: true, http_port: listen_port(main?.listen_http), https_port: listen_port(main?.listen_https) };
}

/** Shell-quotes a string for system()/popen(). */
function sh_quote(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
}

/* quick toggles (#204) */

/** At most this many quick toggles on the dashboard (two rows of four, #307). */
const QUICK_MAX = 8;
/** Stored in `orbo.main.quick` when none is chosen (UCI has no empty list). */
const QUICK_NONE = 'none';

/** Problems with a quick toggle list from the UI: { quick: code }, empty when fine. */
function quick_issues(list) {
	if (type(list) != 'array')
		return { quick: 'required' };

	if (length(list) > QUICK_MAX)
		return { quick: 'too-many' };

	const seen = {};

	for (let id in list) {
		if (type(id) != 'string' || seen[id] ||
		    !match(id, /^(guest-wifi|adblock|vpn-server|main-wifi|tailscale|upnp|pause:([A-Za-z0-9_]+|\*)|vpn-client:[A-Za-z0-9_]+)$/))
			return { quick: 'bad-value' };

		seen[id] = true;
	}

	return {};
}

export {
	QUICK_MAX, QUICK_NONE, quick_issues,
	DIR, UPLOAD, STATE, CHUNK_MAX, BACKUP_MAX, RAM_HEADROOM, BACKUP_SEND_MAX, DAYS, CRON_TAG, REBOOT_CMD, LUCI_CGI,
	schedule, schedule_issues, cron_line, crontab_merge, next_run, mem_available, upload_max,
	start_issues, chunk_issues, is_gzip, check_result, backup_name, upload_view, sh_quote, listen_port, luci_view
};
