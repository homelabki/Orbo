// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of "Block known malicious addresses" (#364): banIP (package `banip`, optional feature
// `banip`), for the rpcd plugin router/ucode/orbo-banip.uc and the one-shot helper
// router/libexec/orbo-banip. No file or process access here. Read against banIP 1.9.2-r6 (OpenWrt
// 25.12 packages feed): its options (`banip.global.ban_*`), feed names (/etc/banip/banip.feeds), run
// state (/var/run/banIP/banIP.runtime.json) and nftables table (`inet banIP`, sets `<feed>.v4` / `.v6`,
// chains `_inbound` and `_outbound`).
// Installed as /usr/share/ucode/orbo/banip.uc, imported as 'orbo.banip'.

'use strict';

import * as U from 'orbo.uciops';
import { UPLINKS } from 'orbo.wan';

const opt = U.opt, list = U.list;

const INIT = '/etc/init.d/banip';
const FEEDS = '/etc/banip/banip.feeds';
const CUSTOM_FEEDS = '/etc/banip/banip.custom.feeds';
const ALLOWLIST = '/etc/banip/banip.allowlist';
const RUNTIME = '/var/run/banIP/banIP.runtime.json';
const PIDFILE = '/var/run/banIP/banIP.pid';
const LOCK = '/var/run/banIP/banIP.lock';
/** Orbo's own state (RAM). */
const DIR = '/var/run/orbo/banip';
const HELPER = '/usr/libexec/orbo-banip';
/** Seconds after which a request the helper did not finish no longer counts as loading. */
const PENDING_MAX = 120;
/** Marks a banip.global that Orbo filled in (DEFAULTS); banIP ignores it. */
const MANAGED = 'orbo_managed';

/**
 * The lists Orbo offers, by banIP feed name. `entries`: their size, rounded up (measured on
 * 2026-12-25), for the memory check. None of them held a private address or a well-known public
 * resolver then, except hagezi (two CGNAT addresses): the allow list covers those.
 */
const LISTS = [
	{ id: 'spamhaus', recommended: true, entries: 2000 },
	{ id: 'dshield', recommended: true, entries: 100 },
	{ id: 'debl', entries: 30000 },
	{ id: 'cinsscore', entries: 15000 },
	{ id: 'hagezi', entries: 40000 },
];
/** A list Orbo does not know (chosen in LuCI). */
const OTHER_ENTRIES = 20000;

/** Memory (MB) that must be available besides the lists; a list takes 1 MB per 1000 entries (nft loads it in one go). */
const MEM_BASE = 64;
/** banIP does not support routers with less than 256 MB; they report a bit less than they have. */
const MEM_TOTAL_MIN = 180;

/**
 * What Orbo writes when banIP has no settings of the user's:
 * - no packet rate limits: banIP's defaults drop above 10 new TCP connections, 100 UDP flows and 25
 *   pings per second for the whole router, which breaks port forwards; fw4 has its own SYN limit;
 * - no log monitor (loglimit 0): it would ban addresses from the system log and look them up at RIPE;
 * - only the router's own WAN address is added by banIP itself (Orbo adds the gateway), not the whole
 *   provider subnet.
 */
const DEFAULTS = {
	ban_autodetect: '0',
	ban_fetchcmd: 'uclient-fetch',
	ban_synlimit: '0',
	ban_udplimit: '0',
	ban_icmplimit: '0',
	ban_loglimit: '0',
	ban_autoallowuplink: 'ip',
};
/** Options of the stock file, and those banIP writes by itself: alone, they are nobody's choice. */
const STOCK = [
	'ban_enabled', 'ban_debug', 'ban_autodetect', 'ban_logterm', 'ban_fetchcmd', 'ban_protov4', 'ban_protov6',
	'ban_ifv4', 'ban_ifv6', 'ban_dev',
];
const STOCK_LOGTERM = ['Exit before auth from', 'luci: failed login'];

/** Never blocked: private, CGNAT and link-local ranges (banIP itself skips loopback and fe80::/10). */
const PRIVATE = ['10.0.0.0/8', '100.64.0.0/10', '169.254.0.0/16', '172.16.0.0/12', '192.168.0.0/16', 'fc00::/7'];

const AUTO_TAG = 'orbo-auto';
const MAX_ALLOW = 200;

/* ── addresses ───────────────────────────────────────────────────────── */

/**
 * "a.b.c.d[/n]" or an IPv6 address or prefix → the canonical text (host bits cleared, no /32 or
 * /128), or null.
 */
function canonical(s) {
	const m = match(trim(`${s ?? ''}`), /^([0-9A-Fa-f.:]+)(\/([0-9]{1,3}))?$/);
	const a = m ? iptoarr(m[1]) : null;

	if (!a)
		return null;

	const bits = length(a) * 8;
	const n = m[3] == null ? bits : int(m[3], 10);

	if (n > bits)
		return null;

	const out = [];

	for (let i, b in a) {
		const keep = n - i * 8;

		push(out, keep >= 8 ? b : (keep <= 0 ? 0 : b & (0xff << (8 - keep)) & 0xff));
	}

	return arrtoip(out) + (n == bits ? '' : `/${n}`);
}

const is_v6 = (a) => index(a, ':') >= 0;

/** Problem with an allow list address typed by the user: 'required', 'bad-address', 'too-wide', or null. */
function address_issue(s) {
	if (type(s) != 'string' || trim(s) == '')
		return 'required';

	const c = canonical(s);

	if (!c || match(c, /^(127\.|0\.|::1?$|::\/|fe[89ab])/))
		return 'bad-address';

	const n = match(c, /\/([0-9]+)$/);

	return n && +n[1] < (is_v6(c) ? 16 : 8) ? 'too-wide' : null;
}

/** A note as it goes after `#` in the allow list: one line, no `#`, 40 characters. */
function clean_name(s) {
	return trim(substr(trim(replace(`${s ?? ''}`, /[#[:cntrl:]]+/g, ' ')), 0, 40));
}

/* ── the allow list file ─────────────────────────────────────────────── */

/**
 * /etc/banip/banip.allowlist → [{ address, name?, kind, auto }], one per line: kind 'ip', 'mac' or
 * 'domain'; auto: written by Orbo, by banIP for the uplink, or by banIP for a domain of the list.
 */
function parse_allow(text) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^[ \t]*([^# \t\r]+)[^#]*(#(.*))?$/);

		if (!m)
			continue;

		const note = trim(m[3] ?? '');
		const e = { address: m[1], kind: 'ip', auto: false };

		if (match(m[1], /^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}(\/[0-9]+)?$/))
			e.kind = 'mac';
		else if (canonical(m[1]) == null)
			e.kind = 'domain';

		if (note == AUTO_TAG || match(note, /^uplink added on /) || match(note, /^'[^']+' added on /))
			e.auto = true;
		else if (note != '')
			e.name = note;

		push(out, e);
	}

	return out;
}

const allow_line = (address, note) => note ? sprintf('%-45s# %s\n', address, note) : `${address}\n`;

/** The file's text with a newline at its end, ready to append to. */
const closed = (text) => text == null || text == '' || substr(text, -1) == '\n' ? (text ?? '') : `${text}\n`;

/** The file with Orbo's own lines replaced by `addresses`; every other line stays as it is. */
function with_auto(text, addresses) {
	const kept = filter(split(closed(text), '\n'), (l) => !match(l, /#[ \t]*orbo-auto[ \t\r]*$/));

	return closed(join('\n', kept)) + join('', map(addresses, (a) => allow_line(a, AUTO_TAG)));
}

function with_entry(text, address, name) {
	return closed(text) + allow_line(address, clean_name(name));
}

/** The file without the user's entry `address` (and what banIP resolved for it, a domain); null when absent. */
function without_entry(text, address) {
	let found = false;
	const kept = filter(split(closed(text), '\n'), (l) => {
		const e = parse_allow(l)[0];

		if (!e)
			return true;

		if (!e.auto && e.address == address) {
			found = true;
			return false;
		}

		return !(e.auto && index(l, `# '${lc(address)}' added on `) >= 0);
	});

	return found ? closed(join('\n', kept)) : null;
}

/** Whether canonical `address` is one of the user's entries. */
function has_entry(text, address) {
	for (let e in parse_allow(text))
		if (!e.auto && (e.address == address || canonical(e.address) == address))
			return true;

	return false;
}

/** Networks of the Internet zones: a zone named `wan`, or with one of Orbo's uplinks. */
function wan_networks(firewall) {
	const out = [];

	for (let name, z in firewall ?? {}) {
		if (z?.['.type'] != 'zone')
			continue;

		const nets = list(z, 'network');

		if (opt(z, 'name') == 'wan' || length(filter(nets, (n) => index(UPLINKS, n) >= 0)))
			for (let n in nets)
				if (index(out, n) < 0)
					push(out, n);
	}

	return out;
}

/* ── what is never blocked ───────────────────────────────────────────── */

/** dnsmasq `server` entries and DHCP option 6 → the DNS addresses they name. */
function dns_of(dhcp) {
	const out = [];

	for (let name, s in dhcp ?? {}) {
		if (s?.['.type'] == 'dnsmasq')
			for (let v in list(s, 'server'))
				push(out, split(match(v, /([^\/]*)$/)[1], /[#@]/)[0]);

		if (s?.['.type'] == 'dhcp')
			for (let v in list(s, 'dhcp_option')) {
				const m = match(v, /^(6|option:dns-server),(.*)$/);

				if (m)
					push(out, ...split(m[2], ','));
			}
	}

	return out;
}

/**
 * The addresses Orbo keeps in the allow list: private ranges, the router's own addresses, its local
 * networks when they are public, every gateway and DNS server. `dump`: netifd's `network.interface
 * dump`; `cfg`: { network, dhcp, firewall }.
 */
function protected_addresses(dump, cfg) {
	const out = [...PRIVATE];
	const wan = wan_networks(cfg?.firewall);
	const add = (a) => {
		const c = canonical(a);

		if (c && !match(c, /^(127\.|0\.|::1?$|::\/|fe[89ab])/) && index(out, c) < 0)
			push(out, c);
	};

	for (let i in dump?.interface ?? []) {
		if (!i?.up || i.interface == 'loopback')
			continue;

		for (let a in [...(i['ipv4-address'] ?? []), ...(i['ipv6-address'] ?? [])]) {
			add(a?.address);
			add(a?.ptpaddress);

			if (index(wan, i.interface) < 0 && a?.address && a?.mask != null)
				add(`${a.address}/${a.mask}`);
		}

		for (let p in [...(i['ipv6-prefix'] ?? []), ...(i['ipv6-prefix-assignment'] ?? [])])
			if (p?.address)
				add(`${p.address}/${p.mask ?? 64}`);

		for (let r in i.route ?? [])
			add(r?.nexthop);

		for (let d in i['dns-server'] ?? [])
			add(d);
	}

	for (let name, s in cfg?.network ?? {})
		if (s?.['.type'] == 'interface')
			for (let d in list(s, 'dns'))
				add(d);

	for (let d in dns_of(cfg?.dhcp))
		add(d);

	return out;
}

/* ── uplinks ─────────────────────────────────────────────────────────── */

/**
 * The uplink options for banIP (every uplink: its own detection finds only the one in use):
 * { ban_ifv4, ban_ifv6, ban_dev, ban_protov4, ban_protov6 }, or null without an uplink. An interface
 * netifd does not know is left out: banIP stops with an error on one. `old`: the current devices, kept
 * for an uplink that is down.
 */
function uplink_options(dump, cfg, old) {
	const v4 = [], v6 = [], dev = [];
	let down = false, has6 = false;

	for (let n in wan_networks(cfg?.firewall)) {
		const s = cfg?.network?.[n];
		const live = filter(dump?.interface ?? [], (i) => i?.interface == n)[0];

		if (!s || !live || opt(s, 'disabled') == '1')
			continue;

		const proto = opt(s, 'proto') ?? '';

		if (proto == 'none')
			continue;

		push(match(proto, /^(dhcpv6|orbo_dhcpv6|6in4|6to4|6rd)$/) ? v6 : v4, n);

		if (length(live['ipv6-address']) || length(live['ipv6-prefix']))
			has6 = true;

		const d = live.l3_device ?? (match(proto, /^(pppoe|pppoa|pptp|l2tp)$/) ? `${proto}-${n}` : (live.device ?? opt(s, 'device')));

		if (!live.up)
			down = true;

		if (d && substr(d, 0, 1) != '@' && index(dev, d) < 0)
			push(dev, d);
	}

	if (down)
		for (let d in old ?? [])
			if (index(dev, d) < 0)
				push(dev, d);

	if (!length(dev) || !length(v4) && !length(v6))
		return null;

	return {
		ban_ifv4: sort(v4), ban_ifv6: sort(v6), ban_dev: sort(dev),
		ban_protov4: length(v4) ? '1' : '0',
		ban_protov6: length(v6) || has6 ? '1' : '0',
	};
}

/** The options of `want` that differ from section `s` ({} when none does). */
function changed(s, want) {
	const out = {};

	for (let k, v in want) {
		const now = type(v) == 'array' ? sort([...list(s, k)]) : opt(s, k);

		if (sprintf('%J', now) != sprintf('%J', v))
			out[k] = v;
	}

	return out;
}

/* ── settings ────────────────────────────────────────────────────────── */

/** True when banip.global holds nothing the user chose: Orbo may write its defaults. */
function untouched(s) {
	if (opt(s, 'ban_enabled') == '1' || length(filter(list(s, 'ban_logterm'), (t) => index(STOCK_LOGTERM, t) < 0)))
		return false;

	for (let k in keys(s ?? {}))
		if (substr(k, 0, 1) != '.' && index(STOCK, k) < 0)
			return false;

	return true;
}

/** banIP's feed file(s) → { name: { descr?, special } }: a valid custom file replaces the stock one. */
function parse_feeds(custom, stock) {
	for (let text in [custom, stock]) {
		let j;

		try {
			j = json(text ?? 'null');
		}
		catch (e) {
			j = null;
		}

		if (type(j) != 'object' || !length(j))
			continue;

		const out = {};

		for (let name, f in j)
			if (match(name, /^[A-Za-z0-9_-]{1,40}$/) && type(f) == 'object')
				out[name] = {
					descr: type(f.descr) == 'string' ? f.descr : null,
					// Needs a key, countries or networks chosen in LuCI.
					special: name == 'country' || name == 'asn' || !!match(`${f.url_4 ?? ''}${f.url_6 ?? ''}`, /\{authkey\}/),
				};

		return out;
	}

	return {};
}

/** Problem with chosen `lists` ('required', 'bad-list', 'not-found'), or null. `current`: ban_feed now. */
function lists_issue(lists, feeds, current) {
	if (type(lists) != 'array' || !length(lists))
		return 'required';

	for (let l in lists) {
		if (type(l) != 'string' || length(filter(lists, (x) => x == l)) > 1)
			return 'bad-list';

		if (index(current, l) < 0 && (!feeds[l] || feeds[l].special))
			return 'not-found';
	}

	return null;
}

/** ban_feed after a choice: what stays keeps its order, new lists go last. */
const merge_lists = (current, lists) => [
	...filter(current, (l) => index(lists, l) >= 0),
	...filter(lists, (l) => index(current, l) < 0),
];

/** MB needed to load list `id`. */
const list_memory = (id) => int(((filter(LISTS, (l) => l.id == id)[0]?.entries ?? OTHER_ENTRIES) + 999) / 1000);

/** /proc/meminfo → { total, available } in MB. */
function meminfo(text) {
	const f = (k) => {
		const m = match(text ?? '', regexp(`(^|\n)${k}:[ \t]*([0-9]+) kB`));

		return m ? int(+m[2] / 1024) : 0;
	};

	return { total: f('MemTotal'), available: f('MemAvailable') };
}

/**
 * Memory needed (MB available) to load `lists`, those in `loaded` already being in memory:
 * { needed, available, total, issue }: issue 'unsupported' (too small a router), 'too-low' or null.
 */
function memory(mem, lists, loaded) {
	const out = { ...mem, needed: MEM_BASE, issue: null };

	for (let l in lists)
		if (index(loaded ?? [], l) < 0)
			out.needed += list_memory(l);

	if (mem.total < MEM_TOTAL_MIN)
		out.issue = 'unsupported';
	else if (mem.available < out.needed)
		out.issue = 'too-low';

	return out;
}

/* ── what banIP does now ─────────────────────────────────────────────── */

/**
 * `nft -tj list table inet banIP` → { sets: [names], lists: { feed: { inbound, outbound } } } in
 * packets dropped (rules of a set, IPv4 and IPv6 together); null without the table.
 */
function parse_table(text) {
	let j;

	try {
		j = json(text ?? 'null');
	}
	catch (e) {
		j = null;
	}

	if (type(j?.nftables) != 'array')
		return null;

	const out = { sets: [], lists: {} };

	for (let o in j.nftables) {
		if (o?.set?.name)
			push(out.sets, o.set.name);

		const dir = { _inbound: 'inbound', _outbound: 'outbound' }[o?.rule?.chain ?? ''];

		if (!dir)
			continue;

		let set = null, packets = null;

		for (let e in o.rule.expr ?? []) {
			const r = e?.match?.right;

			if (type(r) == 'string' && substr(r, 0, 1) == '@')
				set = split(substr(r, 1), '.')[0];

			packets ??= e?.counter?.packets;
		}

		if (set == null || packets == null)
			continue;

		out.lists[set] ??= { inbound: 0, outbound: 0 };
		out.lists[set][dir] += packets;
	}

	return out;
}

const loaded_lists = (table) => {
	const out = {};

	for (let s in table?.sets ?? [])
		out[split(s, '.')[0]] = true;

	return keys(out);
};

/** "12 345 (chains: 7, sets: 10, rules: 22)" → 12345, or null. */
function element_count(s) {
	const m = match(s ?? '', /^([0-9 ]+)\(/);

	return m ? +replace(m[1], / /g, '') : null;
}

/**
 * 'off' | 'loading' | 'active' | 'error', with `reason` for an error: 'no-wan' (no Internet
 * interface), 'no-list' (none of the chosen lists could be loaded), 'stopped' (banIP is not running).
 * f: { enabled, selected, runtime, table, busy (banIP or Orbo's helper is working), uptime, note }.
 */
function state_of(f) {
	if (!f.enabled)
		return { state: 'off' };

	if (f.busy)
		return { state: 'loading' };

	if (f.note == 'no-wan')
		return { state: 'error', reason: 'no-wan' };

	if (f.runtime?.status != 'active' || !f.table)
		// banIP waits 20 s after boot before it starts.
		return f.uptime < 120 ? { state: 'loading' } : { state: 'error', reason: 'stopped' };

	const loaded = loaded_lists(f.table);

	if (length(f.selected) && !length(filter(f.selected, (l) => index(loaded, l) >= 0)))
		return { state: 'error', reason: 'no-list' };

	return { state: 'active' };
}

/** `lists` of the status: Orbo's choice, then the other lists chosen in LuCI. */
function lists_view(feeds, selected, table) {
	const loaded = loaded_lists(table);
	const one = (id, known) => {
		const c = table?.lists?.[id];
		const out = {
			id, known: !!known, selected: index(selected, id) >= 0, recommended: !!known?.recommended,
			loaded: index(loaded, id) >= 0, memory: list_memory(id), inbound: c?.inbound ?? 0, outbound: c?.outbound ?? 0,
		};

		if (!known && feeds[id]?.descr)
			out.description = feeds[id].descr;

		return out;
	};

	return [
		...map(filter(LISTS, (l) => feeds[l.id] || index(selected, l.id) >= 0), (l) => one(l.id, l)),
		...map(filter(selected, (id) => !length(filter(LISTS, (l) => l.id == id))), (id) => one(id, null)),
	];
}

/**
 * What banIP does now, for the plugin and the helper. io: { readfile, stat, access, lsdir, run (F.run) },
 * `c` a uci cursor → { global, selected, enabled, runtime, table, running, locked, busy, note, uptime }.
 * No ubus call here: banIP's own scripts and rpcd both answer on it.
 */
function read_state(io, c, now) {
	const load = (path) => {
		try {
			return json(io.readfile(path) ?? 'null');
		}
		catch (e) {
			return null;
		}
	};
	const g = c.get_all('banip', 'global') ?? {};
	const runtime = load(RUNTIME);
	const pid = trim(io.readfile(PIDFILE) ?? '');
	const running = !!match(pid, /^[1-9][0-9]*$/) && !!io.access(`/proc/${pid}`);
	const pending = +(io.readfile(`${DIR}/pending`) ?? 0);
	const nft = io.run('nft -tj list table inet banIP 2>/dev/null');
	const table = nft[1] == 0 ? parse_table(nft[0]) : null;
	const link = length(filter(io.lsdir('/etc/rc.d') ?? [], (n) => match(n, /^S[0-9]+banip$/))) > 0;
	const locked = running && !!io.access(LOCK);

	return {
		global: g,
		selected: list(g, 'ban_feed'),
		// The boot link too: a file left by an earlier install may still say enabled.
		enabled: opt(g, 'ban_enabled') == '1' && (link || running),
		runtime, table, running, locked,
		busy: (pending > 0 && now - pending >= 0 && now - pending < PENDING_MAX) ||
			running && (runtime?.status == 'processing' || locked && runtime?.status != 'active'),
		note: load(`${DIR}/state.json`)?.note,
		uptime: +(split(io.readfile('/proc/uptime') ?? '', ' ')[0] ?? 0),
	};
}

/* ── when the helper works ───────────────────────────────────────────── */

/** The user's own cron line for banIP: Orbo then leaves the refresh to it. */
function own_cron(text) {
	for (let l in split(text ?? '', '\n'))
		if (!match(l, /^[ \t]*#/) && index(l, INIT) >= 0)
			return true;

	return false;
}

/** Daily refresh: around 4 in the morning (`offset` minutes later), or 26 hours after the last one. */
function refresh_due(now, tm, last, offset) {
	const age = now - (last ?? 0);

	return age >= 26 * 3600 || age >= 20 * 3600 && tm.hour == 4 && tm.min >= (offset % 50);
}

/**
 * Seconds to wait before attempt `n` (1…) at loading the lists that failed: after two attempts a
 * missing list waits for the daily refresh (some are simply empty), nothing loaded at all does not.
 */
const retry_wait = (n, nothing) => n <= 1 ? 600 : (n == 2 ? 3600 : (nothing ? 6 * 3600 : 48 * 3600));

export {
	INIT, FEEDS, CUSTOM_FEEDS, ALLOWLIST, RUNTIME, PIDFILE, LOCK, DIR, HELPER, LISTS, DEFAULTS, PRIVATE, MAX_ALLOW, MEM_BASE,
	canonical, is_v6, address_issue, clean_name, parse_allow, with_auto, with_entry, without_entry, has_entry,
	protected_addresses, wan_networks, uplink_options, changed, untouched, parse_feeds, lists_issue, merge_lists,
	meminfo, memory, parse_table, loaded_lists, element_count, state_of, lists_view, read_state, MANAGED, own_cron, refresh_due, retry_wait
};
