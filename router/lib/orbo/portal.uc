// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the captive portal sign-in (#185, rpcd plugin router/ucode/orbo-wan.uc): the check
// URL, a minimal DNS query (the hotspot's own servers must answer, not dnsmasq), what the HTTP
// answer means, and the nftables ruleset and routing commands that give one device direct access
// through the Wi-Fi uplink for a few minutes.
// No I/O and no native modules. Installed as /usr/share/ucode/orbo/portal.uc ('orbo.portal').

'use strict';

/** Plain HTTP on purpose (a portal cannot redirect HTTPS). Must answer 204 when online. */
const DEFAULT_URL = 'http://cp.cloudflare.com/generate_204';

/** Seconds a device keeps direct access (an nftables set timeout, nothing has to end it). */
const OPEN_SECONDS = 600;

/**
 * Packet mark of these devices: outside mwan3's bits (0x3F00) and pbr's (0xFF0000). The rules come
 * before Orbo's VPN rules (900, 901) and mwan3's (1001 and up).
 */
const MARK = '0x1000000';
const TABLE = 790;
const PRIO_LOCAL = 790;
const PRIO_PORTAL = 791;

/* ── URLs ────────────────────────────────────────────────────────────── */

/** "http://host[:port]/path" → { host, port, path }, null when it is anything else. */
function parse_url(url) {
	if (type(url) != 'string' || length(url) > 512)
		return null;

	const m = match(url, /^http:\/\/([A-Za-z0-9.-]+)(:([0-9]+))?(\/[!-~]*)?$/);

	if (!m || length(m[1]) > 253)
		return null;

	const port = m[3] != null ? +m[3] : 80;

	if (port < 1 || port > 65535)
		return null;

	return { host: m[1], port, path: m[4] ?? '/' };
}

/** The configured check URL (`orbo.portal.url`), or the default when it is missing or invalid. */
function check_url(cfg) {
	const url = cfg?.orbo?.portal?.url;

	return parse_url(url) ? url : DEFAULT_URL;
}

/**
 * A `Location` as an absolute http(s) URL, null when unusable. The browser opens it, so nothing but
 * http(s) and printable ASCII without quotes or angle brackets gets through.
 */
function resolve_location(loc, url) {
	loc = trim(loc ?? '');

	if (!length(loc) || length(loc) > 2048 || match(loc, /[^!-~]/) || match(loc, /["'<>\\]/))
		return null;

	if (match(loc, /^https?:\/\/[^\/]/i))
		return loc;

	if (match(loc, /^\/\/[^\/]/))
		return `http:${loc}`;

	const u = parse_url(url);

	if (u && match(loc, /^\//))
		return `http://${u.host}${u.port != 80 ? `:${u.port}` : ''}${loc}`;

	return null;
}

/* ── DNS (one A question over UDP) ───────────────────────────────────── */

function is_ipv4(s) {
	return type(s) == 'string' && match(s, /^[0-9.]+$/) != null && length(iptoarr(s) ?? []) == 4;
}

function u16(n) {
	return chr((n >> 8) & 255, n & 255);
}

/** The query packet: recursion desired, one question (A, IN). Null for an impossible name. */
function dns_query(id, name) {
	let q = u16(id) + u16(0x0100) + u16(1) + u16(0) + u16(0) + u16(0);

	for (let label in split(name, '.')) {
		if (!length(label) || length(label) > 63)
			return null;

		q += chr(length(label)) + label;
	}

	return q + chr(0) + u16(1) + u16(1);
}

/** Offset after the (possibly compressed) name at `i`, null past the end. */
function skip_name(b, i) {
	while (i < length(b)) {
		const n = ord(b, i);

		if (n == 0)
			return i + 1;

		if ((n & 0xc0) == 0xc0)
			return i + 2;

		i += n + 1;
	}

	return null;
}

/** First IPv4 address of the answer to query `id`, null when there is none. */
function dns_answer(b, id) {
	const size = length(b ?? '');

	if (size < 12)
		return null;

	const w = (i) => ord(b, i) * 256 + ord(b, i + 1);

	// Our id, a response, no error.
	if (w(0) != id || !(ord(b, 2) & 0x80) || (ord(b, 3) & 15))
		return null;

	let i = 12;

	for (let n = w(4); n > 0; n--) {
		i = skip_name(b, i);

		if (i == null || i + 4 > size)
			return null;

		i += 4;
	}

	for (let n = w(6); n > 0; n--) {
		i = skip_name(b, i);

		if (i == null || i + 10 > size)
			return null;

		const len = w(i + 8);

		if (i + 10 + len > size)
			return null;

		if (w(i) == 1 && w(i + 2) == 1 && len == 4)
			return join('.', map([10, 11, 12, 13], (k) => ord(b, i + k)));

		i += 10 + len;
	}

	return null;
}

/* ── HTTP ────────────────────────────────────────────────────────────── */

function http_request(u) {
	const host = u.port != 80 ? `${u.host}:${u.port}` : u.host;

	return `GET ${u.path} HTTP/1.1\r\nHost: ${host}\r\nUser-Agent: Mozilla/5.0\r\nAccept: */*\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n`;
}

/**
 * What the answer to the check means: 204 is `online`; a server error is `offline`; anything else
 * came from a portal. `url` is the page to open: the redirect target, else the check URL itself
 * (the portal answers it with its page).
 */
function classify(head, url) {
	const lines = split(head ?? '', '\n');
	const m = match(lines[0] ?? '', /^HTTP\/1\.[01] ([0-9][0-9][0-9])/);

	if (!m)
		return { state: 'offline', reason: 'no-answer' };

	const status = +m[1];

	if (status == 204)
		return { state: 'online' };

	if (status >= 500 && status != 511)
		return { state: 'offline', reason: 'server-error' };

	let target = null;

	if (status >= 300 && status < 400)
		for (let line in slice(lines, 1)) {
			if (!length(trim(line)))
				break;

			const h = match(line, /^location:(.*)$/i);

			if (h) {
				target = resolve_location(h[1], url);
				break;
			}
		}

	return { state: 'portal', url: target ?? url };
}

/* ── the Wi-Fi uplink ────────────────────────────────────────────────── */

function dump_entry(dump, name) {
	return filter(dump?.interface ?? [], (i) => i?.interface == name)[0];
}

/**
 * The connected Wi-Fi uplink from netifd's dump: { device, gateway?, dns }, null when it is down.
 * `dns` is what its DHCP server announced (IPv4), else its gateway.
 */
function uplink(dump) {
	const i = dump_entry(dump, 'wwan');
	const device = i?.l3_device ?? i?.device;

	if (!i?.up || type(device) != 'string' || !match(device, /^[A-Za-z0-9._@-]{1,15}$/))
		return null;

	const r = { device, dns: filter(i['dns-server'] ?? [], is_ipv4) };

	for (let x in i.route ?? [])
		if (x?.target == '0.0.0.0' && x?.mask == 0 && is_ipv4(x?.nexthop) && x.nexthop != '0.0.0.0') {
			r.gateway = x.nexthop;
			break;
		}

	if (!length(r.dns) && r.gateway)
		r.dns = [r.gateway];

	return r;
}

/** The router's own LAN address: Orbo stays reachable there while the device uses the hotspot's DNS. */
function lan_address(dump) {
	return dump_entry(dump, 'lan')?.['ipv4-address']?.[0]?.address;
}

/* ── the device signing in ───────────────────────────────────────────── */

const addr_key = (a) => join('.', iptoarr(a) ?? []);

/** `ip -6 neigh show` → { <address key>: MAC }. */
function neigh6(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^([0-9a-f:]+) .*lladdr ([0-9a-f:]{17})/);

		if (m)
			out[addr_key(m[1])] = m[2];
	}

	return out;
}

/**
 * The device using Orbo: the most recent (highest inode) connection to Orbo's ports whose peer has
 * a known MAC. `peers` and `arp` as 'orbo.ports' parses them. { ip, mac }, null when unsure
 * (e.g. through a VPN).
 */
function caller(peers, arp, n6) {
	let best = null;

	for (let p in peers) {
		const mac = lc(arp?.[p.ip]?.mac ?? p.mac ?? n6?.[addr_key(p.ip)] ?? '');

		if (match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/) && p.inode > (best?.inode ?? -1))
			best = { ip: p.ip, mac, inode: p.inode };
	}

	return best ? { ip: best.ip, mac: best.mac } : null;
}

/* ── direct access (runtime only) ────────────────────────────────────── */

/**
 * Orbo's own table. Devices in @clients (by MAC, each with its own timeout):
 * - are marked before routing, so the rules below send them out through the Wi-Fi uplink;
 * - have their DNS sent to the hotspot's server: no encrypted DNS, blocklist or rebind protection
 *   between them and the portal's name;
 * - use IPv4 only, so nothing goes around this over another uplink's IPv6 (Orbo itself still
 *   answers over IPv6).
 * Chain names are prefixed: a bare `mark` is an nft keyword and does not parse.
 * Loading it again keeps the devices already in the set. fw4 reloads do not touch it, and fw4 and
 * parental controls still filter what these devices send.
 */
function nft_ruleset(dns) {
	const chain = (name, hook) => `\tchain ${name} { type ${hook}; policy accept; }\n`;
	const rule = (name, r) => `add rule inet orbo_portal ${name} ether saddr @clients ${r}\n`;

	return 'table inet orbo_portal {\n' +
		'\tset clients { type ether_addr; flags timeout; }\n' +
		chain('portal_mark', 'filter hook prerouting priority mangle - 5') +
		chain('portal_dns', 'nat hook prerouting priority dstnat - 5') +
		chain('portal_input', 'filter hook input priority filter - 5') +
		chain('portal_forward', 'filter hook forward priority filter - 5') +
		'}\n' +
		join('', map(['portal_mark', 'portal_dns', 'portal_input', 'portal_forward'], (c) => `flush chain inet orbo_portal ${c}\n`)) +
		rule('portal_mark', `meta nfproto ipv4 meta mark set meta mark | ${MARK}`) +
		rule('portal_dns', `meta nfproto ipv4 meta l4proto { tcp, udp } th dport 53 dnat ip to ${dns}`) +
		rule('portal_input', 'meta nfproto ipv6 meta l4proto { tcp, udp } th dport 53 reject') +
		rule('portal_forward', 'meta nfproto ipv6 reject');
}

/** Puts `mac` in the set with a fresh timeout (adding a present element would keep the old one). */
function client_command(mac) {
	return `nft delete element inet orbo_portal clients '{ ${mac} }' 2>/dev/null; ` +
		`nft add element inet orbo_portal clients '{ ${mac} timeout ${OPEN_SECONDS}s }'`;
}

function unroute_command() {
	return `ip -4 rule del priority ${PRIO_LOCAL} 2>/dev/null; ip -4 rule del priority ${PRIO_PORTAL} 2>/dev/null; ` +
		`ip -4 route flush table ${TABLE} 2>/dev/null`;
}

/** Marked packets: local and LAN routes first, then the Wi-Fi uplink. `up` comes from uplink(). */
function route_command(up) {
	const via = up.gateway ? `via ${up.gateway} dev ${up.device} onlink` : `dev ${up.device}`;

	return `${unroute_command()}; ip -4 route add default ${via} table ${TABLE} && ` +
		`ip -4 rule add fwmark ${MARK}/${MARK} lookup main suppress_prefixlength 0 priority ${PRIO_LOCAL} && ` +
		`ip -4 rule add fwmark ${MARK}/${MARK} lookup ${TABLE} priority ${PRIO_PORTAL}`;
}

function close_command() {
	return `nft delete table inet orbo_portal 2>/dev/null; ${unroute_command()}; true`;
}

/* ── automatic check (#291) ─────────────────────────────────────────── */

/*
 * Nothing shows while the internet works. The connection quality sampler (cron, once a minute) asks
 * `auto_step` whether the Wi-Fi uplink fails its health checks and whether to run the check by itself;
 * the state lives in RAM (/tmp/orbo/portal-watch.json), `orbo.wan portalWatch` reads it back.
 */

/** A failure that starts is checked at once, unless the last check of this network is this recent. */
const AUTO_GAP = 300;

/** While it keeps failing, the check runs again at most this often. */
const AUTO_RECHECK = 1800;

/** The sampler writes the state every minute: older, it says nothing about now. */
const AUTO_STALE = 180;

/**
 * The Wi-Fi uplink fails its health checks: mwan3track says it is offline, or the last two quality
 * samples of the last 3 minutes lost every ping.
 */
function failing(samples, mwan3, now) {
	if (mwan3 == 'offline')
		return true;

	const recent = filter(type(samples) == 'array' ? samples : [], (x) => type(x) == 'object' && x.t > now - AUTO_STALE);

	if (length(recent) < 2)
		return false;

	for (let x in slice(recent, -2))
		if (x.loss != 100)
			return false;

	return true;
}

const KEEP = ['at', 'state', 'url', 'reason'];

/**
 * One sampler run. `prev`: the saved state, `facts`: { ssid (null without a Wi-Fi uplink), up (netifd),
 * failing }. Returns { next (the state to save), check (run the sign-in check now) }.
 */
function auto_step(prev, facts, now) {
	const p = type(prev) == 'object' ? prev : {};
	const ssid = type(facts?.ssid) == 'string' && length(facts.ssid) ? facts.ssid : null;
	const next = { t: now, failing: !!(ssid && facts?.up && facts?.failing) };

	if (ssid == null)
		return { next, check: false };

	next.ssid = ssid;

	const same = p.ssid == ssid;

	if (same)
		for (let k in KEEP)
			if (p[k] != null)
				next[k] = p[k];

	if (!next.failing)
		return { next, check: false };

	const was = same && p.failing === true;

	next.since = was && type(p.since) == 'int' ? p.since : now;

	const age = type(next.at) == 'int' ? now - next.at : null;

	return { next, check: age == null || age >= (was ? AUTO_RECHECK : AUTO_GAP) };
}

/**
 * The state after a check (`PortalCheck` from `orbo.wan portalCheck`). `found` is true when a sign-in
 * page shows up that the previous check of this network did not see: worth an event.
 */
function auto_record(next, result, now) {
	const out = { ...next, at: now, state: result?.state in ['online', 'portal', 'offline', 'not-connected'] ? result.state : 'offline' };

	delete out.url;
	delete out.reason;

	if (out.state == 'portal' && type(result?.url) == 'string')
		out.url = result.url;

	if (out.state == 'offline' && type(result?.reason) == 'string')
		out.reason = result.reason;

	return { next: out, found: out.state == 'portal' && next?.state != 'portal' };
}

/** `PortalWatch` for the UI from the saved state: stale facts read as not failing. */
function auto_view(st, now) {
	const s = type(st) == 'object' ? st : {};
	const fresh = type(s.t) == 'int' && now - s.t <= AUTO_STALE && s.t <= now + 60;
	const out = { failing: fresh && s.failing === true };

	if (type(s.ssid) == 'string')
		out.ssid = s.ssid;

	if (out.failing && type(s.since) == 'int')
		out.since = s.since;

	if (out.ssid && type(s.at) == 'int' && type(s.state) == 'string') {
		out.check = { at: s.at, state: s.state };

		if (s.url)
			out.check.url = s.url;

		if (s.reason)
			out.check.reason = s.reason;
	}

	return out;
}

export {
	DEFAULT_URL, OPEN_SECONDS, MARK, TABLE,
	parse_url, check_url, resolve_location,
	is_ipv4, dns_query, dns_answer,
	http_request, classify,
	uplink, lan_address, neigh6, caller,
	nft_ruleset, client_command, route_command, close_command,
	AUTO_GAP, AUTO_RECHECK, AUTO_STALE, failing, auto_step, auto_record, auto_view
};
