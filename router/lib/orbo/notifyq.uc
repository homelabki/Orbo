// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Notifications (#253): the queue and state in RAM, the list of known devices on flash, and the
// sending, shared by the hotplug writer (/usr/libexec/orbo-event), the safe-apply plugin, the
// cron/flush script (/usr/libexec/orbo-notify) and the orbo.notify plugin. No daemon.
// Installed as /usr/share/ucode/orbo/notifyq.uc ('orbo.notifyq').
//
// Layout (RAM, /tmp/orbo/notify, mode 0700; nothing survives a reboot):
//   queue.json   notifications waiting to be sent: [{ id, event, kind, ts, p }]
//   state.json   { seq, sent: [Unix s of the last hour], fails, retry_at, last, uplinks, online,
//                  down_since, storage_low, hot, update_sig, update_at, update_ok, weekly_next, weekly_queued }
//   weekly.json  the record of the week (#398, router/lib/orbo/weekly.uc), under weekly.lock
//   lock         flock(2) for queue.json and state.json (held briefly, never while sending)
//   send.lock    flock(2) held by the one process that sends (others leave the queue to it)
//   body, msmtprc  the message and msmtp's config while sending (0600, removed after)
// /etc/orbo/notify-known: MAC addresses already seen (one per line), so a device is "new" once.
// /etc/orbo/notify-weekly.json: copy of weekly.json, only while the weekly summary is on (once a day, when an
// outage or a new device is added, when a summary was sent), so a restart loses little and sends nothing twice.
//
// The fs module is passed in (`create(fs, opts)`) so the host unit tests can use an in-memory one.

'use strict';

import * as N from 'orbo.notify';
import * as P from 'orbo.parental';

const DIR = '/tmp/orbo/notify';
const KNOWN = '/etc/orbo/notify-known';
const WEEKLY = '/etc/orbo/notify-weekly.json';
const MSMTP = '/usr/bin/msmtp';
const SCRIPT = '/usr/libexec/orbo-notify';

/** Most MACs kept in the known list (oldest dropped first). */
const MAX_KNOWN = 2000;

function load_json(fs, path, dflt) {
	let v = null;

	try {
		v = json(fs.readfile(path) ?? 'null');
	}
	catch (e) {
		v = null;
	}

	return type(v) == type(dflt) ? v : dflt;
}

function create(fs, opts) {
	const dir = opts?.dir ?? DIR, known_file = opts?.known ?? KNOWN, weekly_file = opts?.weekly ?? WEEKLY;
	const qf = `${dir}/queue.json`, sf = `${dir}/state.json`;

	function ensure_dir() {
		if (!fs.stat('/tmp/orbo') && index(dir, '/tmp/orbo/') == 0)
			fs.mkdir('/tmp/orbo', 0755);

		if (!fs.stat(dir))
			fs.mkdir(dir, 0700);
	}

	function write(path, text) {
		const f = fs.open(`${path}.tmp`, 'w', 0600);

		if (!f)
			return false;

		f.write(text);
		f.close();

		return fs.rename(`${path}.tmp`, path);
	}

	/** Runs fn() holding `name` ('lock' or 'send.lock'); mode 'x' waits, 'xn' gives up (→ false). */
	function locked(name, mode, fn) {
		ensure_dir();

		const l = fs.open(`${dir}/${name}`, 'a', 0600);

		if (l && type(l.lock) == 'function' && !l.lock(mode)) {
			l.close();
			return false;
		}

		let r = null;

		try {
			r = fn();
		}
		catch (e) {
			warn(`orbo.notifyq: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			r = null;
		}

		if (l) {
			if (type(l.lock) == 'function')
				l.lock('u');

			l.close();
		}

		return r;
	}

	const state = () => load_json(fs, sf, {});
	const queue = () => load_json(fs, qf, []);
	const save_state = (s) => write(sf, sprintf('%J', s));
	const save_queue = (q) => write(qf, sprintf('%J', q));

	/** Runs fn(state, queue) under the lock and saves both; returns what fn returns. */
	function update(fn) {
		return locked('lock', 'x', () => {
			const s = state(), q = queue();
			const r = fn(s, q);

			save_state(s);
			save_queue(q);
			return r;
		});
	}

	/**
	 * Queues notifications (from N.uplink_change, N.device_new, …) and returns how many. Internet
	 * back drops a queued "Internet down" (never sent: the line was down); the oldest go past MAX_QUEUE.
	 */
	function enqueue(items) {
		if (!length(items))
			return 0;

		return update((s, q) => {
			for (let it in items) {
				if (it.event == 'internet' && it.kind == 'up')
					for (let i = length(q) - 1; i >= 0; i--)
						if (q[i].event == 'internet' && q[i].kind == 'down')
							splice(q, i, 1);

				s.seq = (s.seq ?? 0) + 1;
				push(q, { ...it, id: s.seq });
			}

			while (length(q) > N.MAX_QUEUE)
				shift(q);

			return length(items);
		}) ?? 0;
	}

	/* ── weekly summary (#398) ─────────────────────────────────────────── */

	const wf = `${dir}/weekly.json`;

	/** The record of the week: RAM, else flash (after a restart), else null. */
	function weekly_read() {
		const ram = load_json(fs, wf, {});

		if (length(ram))
			return ram;

		const flash = load_json(fs, weekly_file, {});

		return length(flash) ? flash : null;
	}

	/** Runs fn(record or null) → { st, flash } under its lock; saves `st` in RAM, and on flash with `flash`. */
	function weekly(fn) {
		return locked('weekly.lock', 'x', () => {
			const r = fn(weekly_read());

			if (!r?.st)
				return false;

			write(wf, sprintf('%J', r.st));

			if (r.flash) {
				const p = match(weekly_file, /^(.*)\/[^\/]+$/);

				if (p && !fs.stat(p[1]))
					fs.mkdir(p[1], 0755);

				write(weekly_file, sprintf('%J', r.st));
			}

			return true;
		});
	}

	/** Summary turned off: the record goes. */
	function weekly_drop() {
		if (weekly_read() == null)
			return;

		locked('weekly.lock', 'x', () => {
			fs.unlink(wf);
			fs.unlink(weekly_file);
		});
	}

	/** Queues the summary for `item.p.slot` unless it was already (one at a time). → queued or not. */
	function enqueue_weekly(item) {
		return !!update((s, q) => {
			if (s.weekly_queued == item.p.slot)
				return false;

			for (let i = length(q) - 1; i >= 0; i--)
				if (q[i].event == 'weekly')
					splice(q, i, 1);

			s.weekly_queued = item.p.slot;
			s.seq = (s.seq ?? 0) + 1;
			push(q, { ...item, id: s.seq });
			return true;
		});
	}

	/* ── known devices ─────────────────────────────────────────────────── */

	function known_list() {
		const t = fs.readfile(known_file);

		return t == null ? null : filter(split(t, '\n'), (l) => length(l) == 17);
	}

	function save_known(macs) {
		while (length(macs) > MAX_KNOWN)
			shift(macs);

		const p = match(known_file, /^(.*)\/[^\/]+$/);

		if (p && !fs.stat(p[1]))
			fs.mkdir(p[1], 0755);

		return write(known_file, join('\n', macs) + '\n');
	}

	/** Adds MACs to the known list (creating it), keeping order and no duplicates. */
	function remember(macs) {
		return locked('lock', 'x', () => {
			const cur = known_list() ?? [], have = {};

			for (let m in cur)
				have[m] = true;

			let added = 0;

			for (let m in macs ?? [])
				if (type(m) == 'string' && length(m) == 17 && !have[m]) {
					push(cur, m);
					have[m] = true;
					added++;
				}

			if (added || known_list() == null)
				save_known(cur);

			return added;
		});
	}

	/**
	 * The device-new notification for a dhcp hotplug call, or null; the MAC is remembered. Without a
	 * known list yet, `seed()` (the devices of the leases file, ARP, static leases) is stored first and
	 * nothing is notified for devices in it.
	 */
	function new_device(env, now, seed) {
		if (known_list() == null)
			remember(seed ? seed() : []);

		const list = known_list() ?? [];
		const it = N.device_new(env, (m) => m in list, now);

		if (it)
			remember([it.p.mac]);

		return it;
	}

	/* ── sending ───────────────────────────────────────────────────────── */

	/** Sends `msg` through channel `id` now. → { ok: true } or { ok: false, code } (N.classify). */
	function send(cfg, id, msg) {
		const files = { body: `${dir}/body`, rc: `${dir}/msmtprc` };
		const req = N.request(cfg, id, msg, files);

		if (!req)
			return { ok: false, code: 'rejected' };

		ensure_dir();

		if (!write(files.body, req.body))
			return { ok: false, code: 'rejected' };

		if (id == 'email' && !write(files.rc, N.msmtprc(cfg.channels.email))) {
			fs.unlink(files.body);
			return { ok: false, code: 'rejected' };
		}

		const p = fs.popen(req.cmd, 'r');
		const out = p ? p.read('all') : '';
		const rc = p ? p.close() : -1;

		fs.unlink(files.body);

		if (id == 'email')
			fs.unlink(files.rc);

		return rc == 0 ? { ok: true } : { ok: false, code: N.classify(id, rc, out) };
	}

	/**
	 * Sends a test message (or `msg`: the weekly summary, #398) through `id` (serialised with flush; quiet
	 * hours and the rate limit do not apply).
	 */
	function test(cfg, id, ctx, now, msg) {
		msg ??= N.message([{ event: 'test', ts: now, p: {} }], ctx);

		const r = locked('send.lock', 'x', () => send(cfg, id, msg)) ?? { ok: false, code: 'rejected' };

		update((s) => {
			s.last = { at: now, test: true, channels: { [id]: r.ok ? 'ok' : r.code } };
		});

		return r;
	}

	/**
	 * Sends what is queued, as one message (the weekly summary in one of its own), unless quiet hours, the
	 * rate limit or a retry delay say to wait. Only one process sends at a time (the others return 'busy'). `ctx`: { cfg, has_email,
	 * host, tz, vendor, now() }. Returns 'sent', 'failed', 'empty', 'off', 'quiet', 'limited', 'wait' or 'busy'.
	 */
	function flush_once(ctx) {
		const r = locked('send.lock', 'xn', () => {
			let out = 'empty';

			// New items may arrive while sending: go round again (at most three messages here).
			for (let round = 0; round < 3; round++) {
				const now = ctx.now();
				let items = null, why = null;

				update((s, q) => {
					for (let i = length(q) - 1; i >= 0; i--)
						if (!N.current(ctx.cfg, q[i], now))
							splice(q, i, 1);

					s.sent = N.recent(s.sent, now);

					if (!length(q))
						why = 'empty';
					else if (!ctx.cfg.enabled || !length(N.ready_channels(ctx.cfg, ctx.has_email)))
						why = 'off';
					else if (N.in_quiet(ctx.cfg, ctx.tz, now))
						why = 'quiet';
					else if (type(s.retry_at) == 'int' && now < s.retry_at)
						why = 'wait';
					else if (!N.rate_ok(s.sent, ctx.cfg.rate_limit, now))
						why = 'limited';
					else {
						// The weekly summary goes alone, after the others, exactly as its preview shows it.
						items = filter(q, (i) => i.event != 'weekly');

						if (!length(items))
							items = [...q];
					}
				});

				if (!items)
					return round ? out : why;

				const msg = N.message(items, ctx);
				const res = {};
				let any = false;

				for (let id in N.ready_channels(ctx.cfg, ctx.has_email)) {
					const x = msg ? send(ctx.cfg, id, msg) : { ok: true };

					res[id] = x.ok ? 'ok' : x.code;
					any ||= x.ok;
				}

				const sent_ids = map(items, (i) => i.id);

				update((s, q) => {
					s.last = { at: now, ok: any, channels: res };

					if (any) {
						for (let i = length(q) - 1; i >= 0; i--)
							if (q[i].id in sent_ids)
								splice(q, i, 1);

						push(s.sent, now);
						delete s.fails;
						delete s.retry_at;
					}
					else {
						s.fails = (s.fails ?? 0) + 1;
						s.retry_at = now + N.backoff(s.fails);
					}
				});

				if (!any)
					return 'failed';

				for (let i in items)
					if (i.event == 'weekly')
						weekly((st) => st ? { st: { ...st, handled: max(st.handled ?? 0, i.p.slot) }, flash: true } : null);

				out = 'sent';
			}

			return out;
		});

		return r === false ? 'busy' : (r ?? 'failed');
	}

	/**
	 * flush_once() until nothing more can go now. A notification queued while another process was
	 * sending found send.lock taken ('busy'); the sender looks at the queue again after letting go of
	 * the lock, so that notification does not wait for the next cron tick.
	 */
	function flush(ctx) {
		let r = 'empty';

		for (let i = 0; i < 3; i++) {
			const x = flush_once(ctx);

			if (x == 'busy')
				return i ? r : x;

			r = x;

			if (!(x in ['sent', 'empty']) || !length(queue()))
				break;
		}

		return r;
	}

	/** { queued, last } for the UI. */
	function status() {
		const s = state();

		return { queued: length(queue()), last: s.last };
	}

	/** Clears the queue (notifications turned off) and the retry delay. */
	function clear() {
		update((s, q) => {
			splice(q, 0, length(q));
			delete s.fails;
			delete s.retry_at;
		});
	}

	return {
		dir, known_file, update, enqueue, remember, known_list, new_device, send, test, flush, status, clear,
		state, weekly_read, weekly, weekly_drop, enqueue_weekly,
	};
}

/** The settings (with secrets) from a uci cursor. */
function settings(cur) {
	return N.config(cur?.get_all('orbo_notify'));
}

/** Orbo's address on the LAN, `http://192.168.1.1:8888/` (HTTP redirects when Force HTTPS is on). */
function ui_url(cur) {
	const first = (v) => type(v) == 'array' ? v[0] : split(v ?? '', ' ')[0];
	const ip = match(first(cur?.get('network', 'lan', 'ipaddr')) ?? '', /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/);
	const port = match(first(cur?.get('uhttpd', 'orbo', 'listen_http')) ?? '', /:([0-9]+)$/);

	return `http://${ip ? ip[0] : '192.168.1.1'}:${port ? port[1] : '8888'}/`;
}

/**
 * What flush() and test() need: { cfg, ui, lang, has_email, host, tz, vendor, now }. `vendor(mac)` is
 * optional (the OUI table is big: only the sender loads it).
 */
function context(fs, cur, vendor) {
	const cfg = settings(cur);
	let tz = null;

	cur?.foreach('system', 'system', (s) => {
		tz ??= s.timezone;
	});

	return {
		cfg,
		ui: ui_url(cur),
		lang: cfg.lang,
		has_email: !!fs.access(MSMTP),
		host: trim(fs.readfile('/proc/sys/kernel/hostname') ?? '') || 'OpenWrt',
		tz: P.parse_tz(tz ?? 'UTC0'),
		vendor,
		now: time,
	};
}

/** Starts the sender detached (it returns at once): `orbo-notify flush`. */
function spawn_flush(system_fn) {
	return (system_fn ?? system)(`${SCRIPT} flush </dev/null >/dev/null 2>&1 &`);
}

/** MAC addresses in dnsmasq's leases file text (`<expiry> <mac> <ip> <name> <id>`). */
function lease_macs(text) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		const f = split(l, ' ');
		const m = lc(f[1] ?? '');

		if (match(m, /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/))
			push(out, m);
	}

	return out;
}

/** MAC addresses of /proc/net/arp's complete entries. */
function arp_macs(text) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		const f = split(trim(l), /[ \t]+/);
		const m = lc(f[3] ?? '');

		if (f[0] != 'IP' && m != '00:00:00:00:00:00' && match(m, /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/))
			push(out, m);
	}

	return out;
}

/**
 * Devices the router already knows, for the first known list: dnsmasq's leases, the ARP table,
 * static leases (`dhcp.@host[].mac`) and Orbo's client names (/etc/orbo/clients.json).
 */
function seed_macs(fs, cur) {
	const out = [...lease_macs(fs.readfile('/tmp/dhcp.leases')), ...arp_macs(fs.readfile('/proc/net/arp'))];

	cur?.foreach('dhcp', 'host', (h) => {
		for (let m in (type(h.mac) == 'array' ? h.mac : split(h.mac ?? '', /[ ,]+/)))
			if (match(lc(m), /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/))
				push(out, lc(m));
	});

	const meta = load_json(fs, '/etc/orbo/clients.json', {});

	for (let m in keys(meta?.meta ?? meta))
		if (match(lc(m), /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/))
			push(out, lc(m));

	return out;
}

/** `apk list --upgradable` (name → version, orbo.packages parse_upgradable) → the update notice or null. */
function update_item(upgradable, now) {
	const names = sort(keys(upgradable ?? {}));

	if (!length(names))
		return null;

	const p = {};

	if (upgradable.orbo)
		p.version = upgradable.orbo;

	const others = length(filter(names, (n) => n != 'orbo'));

	if (others)
		p.count = others;

	return { event: 'update', kind: p.version ? 'orbo' : 'packages', ts: now, p, sig: `${p.version ?? ''}|${others}` };
}

/**
 * The storage notice: `df` of the flash ({ total, used, free }) against the threshold, with the
 * flag in `state.storage_low` (set once, cleared STORAGE_HYSTERESIS points under). → item or null.
 */
function storage_item(state, fl, pct_limit, now) {
	if (!fl?.total)
		return null;

	const pct = int(fl.used * 100 / fl.total);

	if (pct >= pct_limit) {
		if (state.storage_low)
			return null;

		state.storage_low = true;
		return { event: 'storage', kind: 'low', ts: now, p: { pct, free: fl.free } };
	}

	if (pct < pct_limit - N.STORAGE_HYSTERESIS)
		delete state.storage_low;

	return null;
}

export { DIR, KNOWN, WEEKLY, MSMTP, SCRIPT, MAX_KNOWN, create, settings, ui_url, context, spawn_flush, lease_macs, arp_macs, seed_macs, update_item, storage_item };
