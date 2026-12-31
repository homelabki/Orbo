// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Public address (#426): pure logic shared by the rpcd plugin (router/ucode/orbo-pubip.uc) and the one-shot
// runner (router/libexec/orbo-pubip). No I/O here: settings, which way an uplink leads out, the commands of
// a lookup, the checks on the service's answers, and when the automatic mode looks again.
//
// The service is RIPEstat (RIPE NCC), an exception to "no runtime external requests" (docs/api.md): asked
// only when the user presses the button or turned the automatic mode on. Its answers are untrusted: every
// field is checked for type, length and characters, and anything odd is left out.

'use strict';

import { sh_quote } from 'orbo.files';

const DIR = '/tmp/orbo/pubip';
const URL = 'https://stat.ripe.net/data';
const UPLINKS = ['wan', 'wan2', 'wwan'];
const FAMILIES = ['ipv4', 'ipv6'];

/** ip rule priority and routing table of a lookup: before the VPN's rules (900) and mwan3's (1001 and up). */
const ROUTE = 795;

/** Largest answer read, in bytes (RIPEstat's are about 1 KB). */
const MAX_ANSWER = 32768;
/** Seconds without data, seconds for one request, seconds for a whole lookup. */
const IDLE = 8, REQUEST = 15, LOOKUP = 60;
/** A lookup or its lock older than this died. */
const STALE = 150;

/** Automatic mode: at least this long between two lookups of a line, and after a failed one. */
const AUTO_GAP = 1800, RETRY_GAP = 300;

const DEVICE = /^[A-Za-z0-9][A-Za-z0-9._@-]{0,14}$/;

/** The `orbo.pubip` section → { auto, url, service }. HTTPS only; another address falls back to RIPEstat. */
function settings(s) {
	const u = s?.url;
	const good = type(u) == 'string' && length(u) <= 200 &&
		!!match(u, /^https:\/\/[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?(\/[A-Za-z0-9._\/-]*)?$/);
	const url = replace(good ? u : URL, /\/+$/, '');

	return { auto: s?.auto == '1', url, service: match(url, /^https:\/\/([^\/:]+)/)[1] };
}

/* ── addresses ───────────────────────────────────────────────────────── */

const family_of = (ip) => type(ip) != 'string' ? null : { '4': 'ipv4', '16': 'ipv6' }[`${length(iptoarr(ip) ?? [])}`];

/** An address the Internet can see (documentation ranges included: the tests use them). */
function is_public(ip) {
	const p = type(ip) == 'string' ? iptoarr(ip) : null;

	if (!p)
		return false;

	if (length(p) == 16)
		return (p[0] & 0xe0) == 0x20;

	const a = p[0], b = p[1];

	return !(a == 0 || a == 10 || a == 127 || a >= 224 || (a == 100 && b >= 64 && b < 128) || (a == 169 && b == 254) ||
		(a == 172 && b >= 16 && b < 32) || (a == 192 && b == 168) || (a == 192 && b == 0 && p[2] == 0));
}

/** `ip` is in `net`/`bits` (same family). */
function within(ip, net, bits) {
	const a = iptoarr(ip ?? ''), b = iptoarr(net ?? '');

	if (!a || !b || length(a) != length(b) || type(bits) != 'int' || bits < 0 || bits > length(a) * 8)
		return false;

	for (let i = 0; i < length(a) && bits > 0; i++, bits -= 8) {
		const mask = bits >= 8 ? 255 : (0xff00 >> bits) & 255;

		if ((a[i] & mask) != (b[i] & mask))
			return false;
	}

	return true;
}

/** The uplink an interface belongs to (`wan6`, `wan_6` and `wan_4` → `wan`), or null. */
function uplink_of(name) {
	const m = match(name ?? '', /^(wan2|wan|wwan)(6|_6|_4)?$/);

	return m ? m[1] : null;
}

/* ── the way out of an uplink ────────────────────────────────────────── */

/** First of `names` that is up with a default route of the family: { entry, device, gateway? }, or null. */
function way_out(dump, names, any) {
	for (let n in names)
		for (let i in dump?.interface ?? []) {
			const device = i?.l3_device ?? i?.device;

			if (i?.interface != n || !i.up || type(device) != 'string' || !match(device, DEVICE))
				continue;

			for (let r in i.route ?? [])
				if (r?.target == any && r?.mask == 0) {
					const w = { entry: i, device };

					if (r.nexthop && r.nexthop != any && family_of(r.nexthop) == family_of(any))
						w.gateway = r.nexthop;

					return w;
				}
		}

	return null;
}

/**
 * What netifd says of uplink `id`: { ipv4?: { device, gateway?, address? }, ipv6?: { device, gateway?,
 * nets: [[address, bits]] }, own } or null when it leads nowhere. `own` tells whether the line's own
 * addresses changed since a lookup.
 */
function line_of(dump, id) {
	const v4 = way_out(dump, [id, `${id}_4`], '0.0.0.0');
	const v6 = way_out(dump, [id, `${id}6`, `${id}_6`], '::');

	if (!v4 && !v6)
		return null;

	const r = {}, own = [];

	if (v4) {
		const address = v4.entry['ipv4-address']?.[0]?.address;

		r.ipv4 = { device: v4.device };

		if (v4.gateway)
			r.ipv4.gateway = v4.gateway;

		if (address) {
			r.ipv4.address = address;
			push(own, address);
		}
	}

	if (v6) {
		const nets = [];

		for (let p in v6.entry['ipv6-prefix'] ?? [])
			if (is_public(p?.address))
				push(nets, [p.address, p.mask]);

		// Any address of the same /64: the router may use a temporary one.
		for (let a in v6.entry['ipv6-address'] ?? [])
			if (is_public(a?.address))
				push(nets, [arrtoip([...slice(iptoarr(a.address), 0, 8), 0, 0, 0, 0, 0, 0, 0, 0]), 64]);

		r.ipv6 = { device: v6.device, nets };

		if (v6.gateway)
			r.ipv6.gateway = v6.gateway;

		for (let n in nets)
			if (!(`${n[0]}/${n[1]}` in own))
				push(own, `${n[0]}/${n[1]}`);
	}

	r.own = join(' ', own);

	return r;
}

/**
 * The address the service saw cannot be this line's: the line has a public address of its own and it is
 * another one, so something else (a VPN, a relay) carried the request.
 */
function is_elsewhere(line, family, ip) {
	if (family == 'ipv4')
		return is_public(line.ipv4?.address) && iptoarr(line.ipv4.address) != null &&
			!within(ip, line.ipv4.address, 32);

	const nets = line.ipv6?.nets ?? [];

	for (let n in nets)
		if (within(ip, n[0], n[1]))
			return false;

	return length(nets) > 0;
}

/* ── commands ────────────────────────────────────────────────────────── */

const flag = (family) => family == 'ipv6' ? '-6' : '-4';

/** Removes what route_cmd added (also after a run that was killed). */
function unroute_cmd(ip) {
	const out = [];

	for (let f in ['-4', '-6'])
		push(out, `while ${ip} ${f} rule del priority ${ROUTE} 2>/dev/null; do :; done; ${ip} ${f} route flush table ${ROUTE} 2>/dev/null`);

	return `${join('; ', out)}; true`;
}

/**
 * The router's own requests (`iif lo`) to the service's `addresses` leave through this uplink, whatever
 * mwan3, a VPN or the main table say. By address and not with `mwan3 use`: that works without mwan3, and
 * a socket bound to the uplink cannot ask the router's own DNS.
 */
function route_cmd(ip, family, way, addresses) {
	const f = flag(family);
	const via = way.gateway ? `via ${way.gateway} dev ${way.device}${family == 'ipv4' ? ' onlink' : ''}` : `dev ${way.device}`;
	const cmds = [`${ip} ${f} route add default ${via} table ${ROUTE}`];

	for (let a in addresses)
		push(cmds, `${ip} ${f} rule add to ${a} iif lo lookup ${ROUTE} priority ${ROUTE}`);

	return join(' && ', cmds) + ' 2>/dev/null';
}

/** Device in the output of `ip route get`, or null. */
function route_dev(out) {
	return match(out ?? '', / dev ([^ \n]+)/)?.[1];
}

/** One request; the output is the body, then `rc=<exit status>` on a line of its own unless it was too long. */
function fetch_cmd(url, family) {
	return `{ /bin/uclient-fetch ${flag(family)} -q -T ${IDLE} -O - ${sh_quote(url)} 2>/dev/null & p=$!; ` +
		`( sleep ${REQUEST}; kill $p ) >/dev/null 2>&1 & k=$!; wait $p; r=$?; kill $k 2>/dev/null; echo; echo "rc=$r"; } ` +
		`| head -c ${MAX_ANSWER}`;
}

/** Output of fetch_cmd → { data } (RIPEstat's `data` object) or { error }. */
function answer(out) {
	const m = match(out ?? '', /\nrc=([0-9]+)\n$/);

	if (!m)
		return { error: 'bad-answer' };

	if (m[1] != '0')
		return { error: m[1] == '5' ? 'certificate' : m[1] == '8' ? 'refused' : 'unreachable' };

	let j = null;

	try {
		j = json(substr(out, 0, length(out) - length(m[0])));
	}
	catch (e) {
		// not JSON
	}

	return type(j) == 'object' && j.status == 'ok' && type(j.data) == 'object' ? { data: j.data } : { error: 'bad-answer' };
}

/* ── the answers ─────────────────────────────────────────────────────── */

/**
 * Text to show: valid UTF-8 without control, invisible or direction characters, at most `max` bytes (cut
 * between characters). Null when there is nothing to show.
 */
function text(s, max) {
	if (type(s) != 'string')
		return null;

	let out = '';

	for (let i = 0; i < length(s);) {
		const c = ord(s, i);
		const n = c < 0x80 ? 1 : c >= 0xc2 && c < 0xe0 ? 2 : c >= 0xe0 && c < 0xf0 ? 3 : c >= 0xf0 && c < 0xf5 ? 4 : 0;

		if (!n || i + n > length(s))
			return null;

		let cp = n == 1 ? c : c & (0x7f >> n);

		for (let k = 1; k < n; k++) {
			const d = ord(s, i + k);

			if ((d & 0xc0) != 0x80)
				return null;

			cp = (cp << 6) | (d & 0x3f);
		}

		if (cp < 0x20 || (cp >= 0x7f && cp < 0xa0) || (cp >= 0xd800 && cp < 0xe000) || (cp >= 0x200b && cp <= 0x200f) ||
		    (cp >= 0x2028 && cp <= 0x202e) || (cp >= 0x2060 && cp <= 0x206f) || cp == 0xfeff)
			return null;

		if (length(out) + n > max)
			break;

		out += substr(s, i, n);
		i += n;
	}

	out = trim(out);

	return length(out) ? out : null;
}

/** `whats-my-ip` → the address, or null when it is not a public one of this family. */
function parse_ip(data, family) {
	const ip = data?.ip;

	return family_of(ip) == family && is_public(ip) ? arrtoip(iptoarr(ip)) : null;
}

/** `prefix-overview` → { prefix?, asn?, holder? }. */
function parse_network(data, ip) {
	const r = {};
	const p = type(data?.resource) == 'string' && length(data.resource) <= 64 ? split(data.resource, '/') : [];

	if (length(p) == 2 && match(p[1], /^[0-9]{1,3}$/) && within(ip, p[0], +p[1]))
		r.prefix = `${arrtoip(iptoarr(p[0]))}/${+p[1]}`;

	const as = type(data?.asns) == 'array' ? data.asns[0] : null;

	if (type(as) == 'object' && type(as.asn) == 'int' && as.asn > 0 && as.asn <= 4294967295) {
		r.asn = as.asn;

		const holder = text(as.holder, 120);

		if (holder)
			r.holder = holder;
	}

	return r;
}

/** `reverse-dns-ip` → the first host name, or null. */
function parse_name(data) {
	const n = type(data?.result) == 'array' ? data.result[0] : null;

	if (type(n) != 'string' || length(n) > 254 || !match(n, /^[A-Za-z0-9_][A-Za-z0-9._-]*$/))
		return null;

	return replace(n, /\.$/, '');
}

const COUNTRY = /^[A-Z][A-Z]$/;

/** `maxmind-geo-lite` → { country, city? }, or null. */
function parse_place(data) {
	const res = type(data?.located_resources) == 'array' ? data.located_resources[0] : null;
	const l = type(res?.locations) == 'array' ? res.locations[0] : null;

	if (type(l?.country) != 'string' || !match(l.country, COUNTRY))
		return null;

	const r = { country: l.country }, city = text(l.city, 80);

	if (city)
		r.city = city;

	return r;
}

/** `rir-geo` → { country, registered: true } (where the address block is registered), or null. */
function parse_registry(data) {
	const c = type(data?.located_resources) == 'array' ? data.located_resources[0]?.location : null;

	return type(c) == 'string' && match(c, COUNTRY) ? { country: c, registered: true } : null;
}

/* ── state ───────────────────────────────────────────────────────────── */

/**
 * Whether the automatic mode looks now. `rec`: the line's saved record, `line`: line_of(). `why`: 'ifup', the
 * line just came up (behind another router its own address does not tell that the external one changed), or
 * 'clock', the clock was just set (before that, certificates look out of date).
 */
function due(cfg, rec, line, now, why) {
	if (!cfg.auto || !line)
		return false;

	if (type(rec?.tried) != 'int' || rec.tried > now)
		return true;

	const age = now - rec.tried;

	if (rec.error)
		return age >= RETRY_GAP || (why == 'clock' && rec.error == 'certificate');

	return age >= AUTO_GAP && (rec.own != line.own || (why == 'ifup' && !is_public(line.ipv4?.address)));
}

/** `PublicAddressLine` for the UI. */
function view_line(cfg, id, rec, line, running, now) {
	const r = { interface: id, running: !!running };

	if (type(rec) != 'object')
		rec = null;

	if (rec?.error)
		r.error = rec.error;

	if (rec?.tried)
		r.tried = rec.tried;

	if (rec?.result) {
		r.result = rec.result;
		r.changed = !!line && rec.own != line.own;
	}

	r.due = !running && due(cfg, rec, line, now);

	return r;
}

export {
	DIR, UPLINKS, FAMILIES, LOOKUP, STALE, AUTO_GAP, RETRY_GAP,
	settings, family_of, is_public, within, uplink_of, line_of, is_elsewhere,
	unroute_cmd, route_cmd, route_dev, fetch_cmd, answer,
	text, parse_ip, parse_network, parse_name, parse_place, parse_registry, due, view_line
};
