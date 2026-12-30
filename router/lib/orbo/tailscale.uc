// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// tailscale (#209): pure logic for `orbo.tailscale` (router/ucode/orbo-tailscale.uc). Parses
// `tailscale status --json` and `tailscale debug prefs`, builds the `tailscale set` arguments, and
// the firewall zone for tailscale0 as orbo.apply ops. No file or process access here.
// Installed as /usr/share/ucode/orbo/tailscale.uc, imported as 'orbo.tailscale'.
//
// Firewall (staged through orbo.apply, never committed directly):
//   network.orbo_ts        interface: proto none, device tailscale0 (as the OpenWrt wiki does: fw4
//                          renders forwardings into the zone only while tailscale0 exists; the iface
//                          hotplug reloads fw4 when tailscaled creates it)
//   firewall.orbo_ts       zone `tailscale`: network orbo_ts, input/output/forward ACCEPT (like
//                          lan: tailnet devices reach the router and Orbo), masq + mtu_fix
//   firewall.orbo_ts_lan   forwarding tailscale → lan (LAN routes)
//   firewall.orbo_lan_ts   forwarding lan → tailscale (home devices reach the tailnet)
//   firewall.orbo_ts_wan   forwarding tailscale → wan (exit node)

'use strict';

import * as U from 'orbo.uciops';
import { sh_quote } from 'orbo.files';

const DEVICE = 'tailscale0';
const ZONE = 'tailscale';
const LABEL = 'Tailscale';
const DIR = '/var/run/orbo/tailscale';
const MAX_PEERS = 100;
const EXIT_ROUTES = ['0.0.0.0/0', '::/0'];
/** Tailscale auth keys: `tskey-auth-…`, `tskey-…`; OAuth secrets (`tskey-client-…`) too. */
/** Then 8 to 200 characters, checked apart: see labels_fit in orbo.uciops (#403). */
const AUTH_KEY = /^tskey-[A-Za-z0-9_-]+$/;
const URL = /^https:\/\/[A-Za-z0-9.-]+(:[0-9]+)?\/[A-Za-z0-9._~\/?#&=%+:@-]*$/;

/** Firewall sections Orbo owns. */
const SECTIONS = ['orbo_ts', 'orbo_ts_lan', 'orbo_lan_ts', 'orbo_ts_wan'];

function is_auth_key(k) {
	return type(k) == 'string' && !!match(k, AUTH_KEY) && length(k) >= 14 && length(k) <= 206;
}

/** A login URL from tailscale, safe to show as a link; else null. */
function clean_url(u) {
	return type(u) == 'string' && length(u) <= 512 && match(u, URL) ? u : null;
}

/** The login URL in `tailscale login` output ("To authenticate, visit:\n\n\thttps://…"). */
function url_in_log(text) {
	for (let l in split(text ?? '', '\n')) {
		const u = clean_url(trim(l));

		if (u)
			return u;
	}

	return null;
}

function parse_json(text) {
	try {
		const v = json(text ?? '');

		return type(v) == 'object' ? v : null;
	}
	catch (e) {
		return null;
	}
}

/** Days since 1970-01-01 of a civil date (Howard Hinnant's algorithm). */
function days_from_civil(y, m, d) {
	y -= m <= 2 ? 1 : 0;

	const era = int((y >= 0 ? y : y - 399) / 400);
	const yoe = y - era * 400;
	const doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1;
	const doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy;

	return era * 146097 + doe - 719468;
}

/** RFC 3339 time (`2026-12-03T10:20:30.123Z`, `…+01:00`) → Unix seconds; null for Go's zero time. */
function iso_time(s) {
	const m = type(s) == 'string' ? match(s, /^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?(Z|([+-])([0-9]{2}):([0-9]{2}))$/) : null;

	if (!m || +m[1] < 1971)
		return null;

	let t = days_from_civil(+m[1], +m[2], +m[3]) * 86400 + +m[4] * 3600 + +m[5] * 60 + +m[6];

	if (m[8] != 'Z')
		t -= (m[9] == '-' ? -1 : 1) * (+m[10] * 3600 + +m[11] * 60);

	return t;
}

function strings(v) {
	return type(v) == 'array' ? filter(v, (x) => type(x) == 'string') : [];
}

/** `name.tail1234.ts.net.` → `name.tail1234.ts.net`. */
function dns_name(v) {
	return type(v) == 'string' && v != '' ? rtrim(v, '.') : null;
}

/** BackendState → Orbo's state. */
function state_of(backend) {
	switch (backend) {
	case 'Running': return 'running';
	case 'NeedsLogin': return 'needs-login';
	case 'NeedsMachineAuth': return 'needs-approval';
	case 'Starting': return 'starting';
	case 'Stopped': return 'stopped';
	case 'NoState': return 'starting';
	default: return 'unknown';
	}
}

function peer_view(id, p) {
	const out = {
		id,
		name: type(p.HostName) == 'string' && p.HostName != '' ? p.HostName : (split(dns_name(p.DNSName) ?? id, '.')[0]),
		ips: strings(p.TailscaleIPs),
		online: p.Online === true,
		exit_node: p.ExitNode === true,
		exit_node_option: p.ExitNodeOption === true,
		rx: type(p.RxBytes) == 'int' ? p.RxBytes : 0,
		tx: type(p.TxBytes) == 'int' ? p.TxBytes : 0,
		routes: filter(strings(p.PrimaryRoutes), (r) => index(EXIT_ROUTES, r) < 0),
	};
	const dn = dns_name(p.DNSName), seen = iso_time(p.LastSeen);

	if (dn)
		out.dns_name = dn;

	if (type(p.OS) == 'string' && p.OS != '')
		out.os = p.OS;

	if (seen != null)
		out.last_seen = seen;

	return out;
}

/**
 * `tailscale status --json` → { state, backend_state, auth_url?, version?, tailnet?, hostname?,
 * dns_name?, ips, online, key_expiry?, peers, primary_routes, allowed_ips, health }, or null when it
 * is not a status.
 */
function parse_status(text) {
	const s = parse_json(text);

	if (s == null || type(s.BackendState) != 'string')
		return null;

	const self = type(s.Self) == 'object' ? s.Self : {};
	const out = {
		state: state_of(s.BackendState),
		backend_state: s.BackendState,
		ips: strings(s.TailscaleIPs),
		online: self.Online === true,
		peers: [],
		primary_routes: strings(self.PrimaryRoutes),
		allowed_ips: strings(self.AllowedIPs),
		health: slice(strings(s.Health), 0, 10),
	};
	const url = clean_url(s.AuthURL);

	if (url)
		out.auth_url = url;

	if (type(s.Version) == 'string')
		out.version = split(s.Version, '-')[0];

	const tailnet = s.CurrentTailnet?.Name;

	if (type(tailnet) == 'string' && tailnet != '')
		out.tailnet = tailnet;

	if (type(self.HostName) == 'string' && self.HostName != '')
		out.hostname = self.HostName;

	const dn = dns_name(self.DNSName);

	if (dn)
		out.dns_name = dn;

	const exp = iso_time(self.KeyExpiry);

	if (exp != null)
		out.key_expiry = exp;

	const peers = [];

	for (let id, p in (type(s.Peer) == 'object' ? s.Peer : {}))
		if (type(p) == 'object')
			push(peers, peer_view(type(p.ID) == 'string' && p.ID != '' ? p.ID : id, p));

	// Online first, then by name.
	out.peers = slice(sort(peers, (a, b) => (b.online - a.online) || (lc(a.name) < lc(b.name) ? -1 : lc(a.name) > lc(b.name) ? 1 : 0)), 0, MAX_PEERS);

	return out;
}

/**
 * `tailscale debug prefs` → { exit_node, lan_routes, accept_routes, routes } (routes: the advertised
 * routes that are not the exit node's), or null.
 */
function parse_prefs(text) {
	const p = parse_json(text);

	if (p == null)
		return null;

	const adv = strings(p.AdvertiseRoutes);
	const routes = filter(adv, (r) => index(EXIT_ROUTES, r) < 0);

	return {
		exit_node: index(adv, '0.0.0.0/0') >= 0 || index(adv, '::/0') >= 0,
		lan_routes: length(routes) > 0,
		accept_routes: p.RouteAll === true,
		routes,
	};
}

/** What the admin console approved: { exit_node, lan_routes } (routes in Self.AllowedIPs / PrimaryRoutes). */
function approved(st, prefs) {
	const have = [...(st?.allowed_ips ?? []), ...(st?.primary_routes ?? [])];
	const all = (list) => length(list) > 0 && length(filter(list, (r) => index(have, r) < 0)) == 0;

	return {
		exit_node: !!prefs?.exit_node && index(have, '0.0.0.0/0') >= 0,
		lan_routes: !!prefs?.lan_routes && all(prefs.routes),
	};
}

/** The LAN subnets to advertise: every IPv4 network of the `lan` firewall zone's interfaces. */
function lan_subnets(cfg) {
	const nets = [];
	let zone = null;

	for (let s in U.sections(cfg, 'firewall', 'zone'))
		if (U.opt(s, 'name') == 'lan')
			zone = s;

	const ifaces = zone ? U.list(zone, 'network') : ['lan'];

	for (let i in ifaces) {
		const c = U.iface_cidr(cfg?.network?.[i]);

		if (c) {
			const n = `${U.int_to_ip(U.net_of(c.address, c.mask))}/${c.mask}`;

			if (index(nets, n) < 0)
				push(nets, n);
		}
	}

	return nets;
}

/** Options with the defaults of a fresh install where prefs are unknown. */
function merged_options(cur, args) {
	const o = { exit_node: !!cur?.exit_node, lan_routes: !!cur?.lan_routes, accept_routes: !!cur?.accept_routes };

	for (let k in ['exit_node', 'lan_routes', 'accept_routes'])
		if (type(args?.[k]) == 'bool')
			o[k] = args[k];

	return o;
}

/** Problems with setOptions arguments: { field: code } or null. */
function options_issues(args) {
	const f = {};
	let any = false;

	for (let k in ['exit_node', 'lan_routes', 'accept_routes']) {
		if (args?.[k] == null)
			continue;

		any = true;

		if (type(args[k]) != 'bool')
			f[k] = 'bad-value';
	}

	if (!any)
		f.options = 'required';

	return length(f) ? f : null;
}

/**
 * A route shared by a peer that overlaps a LAN subnet, or null. With accept-routes Tailscale's table
 * (52, ip rule 1370 in 1.104) comes before `main`: such a route would take the router's traffic to its own LAN
 * (and the UI) into the tunnel, so setOptions refuses accept_routes then.
 */
function lan_overlap(peers, subnets) {
	for (let p in peers ?? [])
		for (let r in p.routes ?? []) {
			const a = U.parse_cidr(r);

			if (!a)
				continue;

			for (let n in subnets) {
				const b = U.parse_cidr(n);

				if (b && U.overlaps(a, b))
					return { peer: p.name, route: r, subnet: n };
			}
		}

	return null;
}

/** `tailscale set` arguments (each one shell-quoted by the caller) for the options. */
function set_args(o, subnets) {
	return [
		`--advertise-exit-node=${o.exit_node ? 'true' : 'false'}`,
		`--advertise-routes=${o.lan_routes ? join(',', subnets) : ''}`,
		`--accept-routes=${o.accept_routes ? 'true' : 'false'}`,
	];
}

function zone_covers(z) {
	return U.opt(z, 'name') == ZONE || index(U.list(z, 'device'), DEVICE) >= 0;
}

/**
 * The firewall for tailscale0: 'orbo' (Orbo's zone is there), 'custom' (another zone named
 * `tailscale`, holding tailscale0 or an interface on it: left alone), 'none'.
 */
function firewall_state(cfg) {
	if (cfg?.firewall?.orbo_ts)
		return 'orbo';

	const ts_ifaces = [];

	for (let name, s in cfg?.network ?? {})
		if (name != 'orbo_ts' && s?.['.type'] == 'interface' && (U.opt(s, 'device') == DEVICE || U.opt(s, 'ifname') == DEVICE))
			push(ts_ifaces, name);

	for (let z in U.sections(cfg, 'firewall', 'zone')) {
		if (zone_covers(z))
			return 'custom';

		for (let n in U.list(z, 'network'))
			if (index(ts_ifaces, n) >= 0)
				return 'custom';
	}

	return 'none';
}

/** Ops for setFirewall: add or remove Orbo's zone and forwardings. */
function firewall_ops(cfg, enabled) {
	const b = U.builder(cfg);

	if (enabled) {
		b.ensure('network', 'interface', 'orbo_ts', { proto: 'none', device: DEVICE });
		b.ensure('firewall', 'zone', 'orbo_ts', {
			name: ZONE, network: ['orbo_ts'], device: [], input: 'ACCEPT', output: 'ACCEPT', forward: 'ACCEPT',
			masq: '1', mtu_fix: '1',
		});
		b.ensure('firewall', 'forwarding', 'orbo_ts_lan', { src: ZONE, dest: 'lan' });
		b.ensure('firewall', 'forwarding', 'orbo_lan_ts', { src: 'lan', dest: ZONE });
		b.ensure('firewall', 'forwarding', 'orbo_ts_wan', { src: ZONE, dest: 'wan' });
	}
	else {
		for (let s in SECTIONS)
			b.remove('firewall', s);

		b.remove('network', 'orbo_ts');
	}

	return b.ops();
}

/** The live part of a status reply when tailscaled does not answer. */
function stopped() {
	return { state: 'stopped', ips: [], online: false, peers: [], health: [] };
}

/* ── LocalAPI (tailscaled's Unix socket) ─────────────────────────────── */

/** tailscaled's LocalAPI socket (Linux default; the stock init script and orbo-tailscale keep it). */
const SOCKET = '/var/run/tailscale/tailscaled.sock';

/** HTTP/1.1 request for a LocalAPI GET (`status`, `prefs`). */
function localapi_request(name) {
	return `GET /localapi/v0/${name} HTTP/1.1\r\nHost: local-tailscaled.sock\r\nSec-Tailscale: localapi\r\nAccept: application/json\r\nConnection: close\r\n\r\n`;
}

/** A whole HTTP/1.1 response → { status, body } (Content-Length, chunked, or up to the end); null if unreadable. */
function http_body(raw) {
	if (type(raw) != 'string')
		return null;

	const end = index(raw, '\r\n\r\n');

	if (end < 0)
		return null;

	const head = split(substr(raw, 0, end), '\r\n');
	const m = match(head[0], /^HTTP\/1\.[01] ([0-9]{3})/);

	if (!m)
		return null;

	const hdr = {};

	for (let i = 1; i < length(head); i++) {
		const h = match(head[i], /^([^:]+):[ \t]*(.*)$/);

		if (h)
			hdr[lc(h[1])] = trim(h[2]);
	}

	let body = substr(raw, end + 4);

	if (index(lc(hdr['transfer-encoding'] ?? ''), 'chunked') >= 0) {
		let out = '', pos = 0;

		for (;;) {
			const nl = index(substr(body, pos), '\r\n');

			if (nl < 0)
				return null;

			const n = hex(trim(split(substr(body, pos, nl), ';')[0]));

			if (type(n) != 'int' || n < 0)
				return null;

			if (n == 0)
				break;

			pos += nl + 2;
			out += substr(body, pos, n);
			pos += n + 2;

			if (pos > length(body))
				return null;
		}

		body = out;
	}
	else if (hdr['content-length'] != null) {
		const n = +hdr['content-length'];

		if (type(n) != 'int' || length(body) < n)
			return null;

		body = substr(body, 0, n);
	}

	return { status: +m[1], body };
}

export {
	DEVICE, ZONE, LABEL, DIR, MAX_PEERS, EXIT_ROUTES, SECTIONS, SOCKET, localapi_request, http_body,
	is_auth_key, clean_url, url_in_log, iso_time, state_of, parse_status, parse_prefs, approved,
	lan_subnets, merged_options, options_issues, lan_overlap, set_args, firewall_state, firewall_ops, stopped
};
