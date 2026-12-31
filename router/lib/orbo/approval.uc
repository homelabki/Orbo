// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Device approval (#358): a device the router does not know joins the network, gets an address and DNS
// and reaches Orbo, but its traffic to the Internet is dropped until it is approved. Pure logic shared by
// the one-shot script (router/libexec/orbo-approval), the rpcd plugin (router/ucode/orbo-approval.uc),
// the client list and the notifications. Installed as /usr/share/ucode/orbo/approval.uc ('orbo.approval').
//
// - On or off: UCI `orbo.approval.enabled` (safe apply). The approved MACs: LIST, a JSON file on flash,
//   written only when the list changes ({ v: 1, macs: { mac: Unix s } }).
// - Fail open: when LIST is missing, unreadable or empty nothing is dropped and `reason` says why.
//   A list is made only when the user turns the feature on (SEED, a RAM marker): never by itself,
//   which would quietly approve whoever is there.
// - Enforced by the table `inet orbo_approval` (router/nftables.d/ruleset-post/91-orbo-approval.nft).

'use strict';

import * as C from 'orbo.clients';

const LIST = '/etc/orbo/approved.json';
const DIR = '/tmp/orbo/approval';
const STATE = `${DIR}/state.json`;
const SEED = `${DIR}/seed`;
const SCRIPT = '/usr/libexec/orbo-approval';
const NFT_INCLUDE = '/usr/share/nftables.d/ruleset-post/91-orbo-approval.nft';
const TABLE = 'orbo_approval';

/** Most approved devices kept. */
const MAX_MACS = 4000;

/** Exit statuses of `orbo-approval approve|revoke`. */
const EXIT = { ok: 0, failed: 1, usage: 2, no_list: 3, write: 4, last: 5, full: 6 };

const UPLINK = /^(wan2?|wwan)(_?6)?$/;
const DEVICE = /^[A-Za-z0-9_.@:-]{1,15}$/;

/** Lower-case, colon-separated MAC (the list's and nft's form), or null. */
function mac_of(v) {
	const m = C.norm_mac(v);

	return m ? lc(m) : null;
}

/* ── the approved list ───────────────────────────────────────────────── */

/** The approved devices { mac: Unix s } from LIST's text, or null when it is missing, damaged or empty. */
function parse_list(text) {
	let j = null;

	try {
		j = json(text ?? 'null');
	}
	catch (e) {
		return null;
	}

	if (type(j) != 'object' || j.v !== 1 || type(j.macs) != 'object')
		return null;

	const out = {};

	for (let k, t in j.macs) {
		const m = mac_of(k);

		if (m)
			out[m] = type(t) == 'int' ? t : 0;
	}

	return length(out) ? out : null;
}

function list_text(macs) {
	return sprintf('%J\n', { v: 1, macs });
}

/** `macs` plus `add` (any spelling) approved at `now`; never more than MAX_MACS. */
function merge(macs, add, now) {
	const out = { ...(macs ?? {}) };

	for (let a in add ?? []) {
		const m = mac_of(a);

		if (m && out[m] == null && length(out) < MAX_MACS)
			out[m] = now;
	}

	return out;
}

/* ── which networks, which mode ──────────────────────────────────────── */

function words(v) {
	return type(v) == 'array' ? v : filter(split(v ?? '', /[ \t]+/), (x) => length(x));
}

function default_route(i) {
	return length(filter(i.route ?? [], (r) => r.mask == 0 && r.target in ['0.0.0.0', '::'])) > 0;
}

/**
 * Why this router cannot filter devices, or null: `ap` (access point or satellite: the main router
 * routes) or `bridge` (relayed Wi-Fi uplink: the box in front hands out DNS and addresses).
 * `cfg`: { orbo, network, firewall } UCI configs, `dump`: `network.interface dump`.
 */
function mode_of(cfg, dump) {
	if (cfg?.orbo?.mesh?.role in ['ap', 'satellite', 'switch'])
		return 'ap';

	if (length(C.relayed_networks(cfg?.network)))
		return 'bridge';

	// An access point set up by hand: the only way out is the LAN itself.
	const out = map(filter(dump?.interface ?? [], (i) => i.up && default_route(i)), (i) => i.interface);

	return length(out) && !length(filter(out, (n) => n != 'lan')) ? 'ap' : null;
}

/**
 * The home networks: [{ name, device }], static interfaces that are up, except uplinks (by name, by their
 * firewall zone: masquerading or holding an uplink, or by carrying the default route).
 */
function home_networks(cfg, dump) {
	const away = {}, away_dev = {}, out = [];

	for (let n, z in cfg?.firewall ?? {}) {
		if (z?.['.type'] != 'zone')
			continue;

		const nets = words(z.network);

		if ('lan' in nets)
			continue;

		if (z.masq == '1' || length(filter(nets, (x) => match(x, UPLINK))))
			for (let x in nets)
				away[x] = true;
	}

	const is_away = (i) => i.interface != 'lan' && (away[i.interface] || match(i.interface, UPLINK) || default_route(i));
	const dev = (i) => i.l3_device ?? i.device;

	for (let i in dump?.interface ?? [])
		if (is_away(i) && dev(i))
			away_dev[dev(i)] = true;

	for (let i in dump?.interface ?? []) {
		const d = dev(i);

		// The TV box's network (#425) takes no other device, and the box needs its service at once.
		if (!i.up || i.proto != 'static' || i.interface in ['loopback', 'orbo_tv'] || is_away(i) || !d || !match(d, DEVICE) || away_dev[d])
			continue;

		push(out, { name: i.interface, device: d });
	}

	return out;
}

/* ── nftables ────────────────────────────────────────────────────────── */

/** The RAM rules file: the approved set and the one drop rule. Comment only when nothing is enforced. */
function nft_rules(macs, devices) {
	const ok = filter(map(sort(keys(macs ?? {})), mac_of), (m) => m);
	const devs = uniq(filter(devices ?? [], (d) => match(d, DEVICE)));

	if (!length(ok) || !length(devs))
		return '# not enforced\n';

	const home = join(', ', map(devs, (d) => `"${d}"`));

	return `add element inet ${TABLE} approved { ${join(', ', ok)} }\n` +
		`add rule inet ${TABLE} forward iifname { ${home} } oifname != { ${home} } ether saddr != @approved counter drop comment "orbo approval"\n`;
}

/** The include with the rules in place of its `include` line: one text `nft -c` can check. */
function nft_check(include, rules) {
	return replace(include ?? '', /(^|\n)include "[^"\n]*"/, () => '\n' + rules);
}

/* ── neighbours (addresses whose connections are cut) ────────────────── */

/** `ip neigh show` → [{ ip, dev, mac }]. */
function parse_neigh(text) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		const m = match(l, /^([0-9A-Fa-f.:]+) dev ([^ ]+) .*lladdr ([0-9A-Fa-f:]{17})/);
		const mac = m ? mac_of(m[3]) : null;

		if (mac)
			push(out, { ip: m[1], dev: m[2], mac });
	}

	return out;
}

/** The addresses of home devices that are not approved: `neigh` parse_neigh(), `leases` C.parse_leases(). */
function cut_list(neigh, leases, devices, macs) {
	const out = {};

	for (let n in neigh ?? [])
		if (n.dev in devices && macs[n.mac] == null)
			out[n.ip] = true;

	for (let l in leases ?? [])
		if (macs[mac_of(l.mac)] == null)
			out[l.ip] = true;

	return sort(keys(out));
}

/* ── the script's state, for the readers ─────────────────────────────── */

/** STATE's text → the state object, or null. */
function parse_state(text) {
	let s = null;

	try {
		s = json(text ?? 'null');
	}
	catch (e) {
		s = null;
	}

	return type(s) == 'object' ? s : null;
}

/** True when `mac` is kept off the Internet: approval enforced and the device not in the list. */
function waiting(st, mac) {
	const m = mac_of(mac);

	return !!m && st?.active === true && type(st.macs) == 'object' && st.macs[m] == null;
}

/** The ops that turn approval on or off, on the session's view of /etc/config/orbo. */
function enable_ops(raw, on) {
	const values = { enabled: on ? '1' : '0' };

	return raw?.approval
		? [{ op: 'set', config: 'orbo', section: 'approval', values }]
		: [{ op: 'add', config: 'orbo', type: 'approval', name: 'approval', values }];
}

export {
	LIST, DIR, STATE, SEED, SCRIPT, NFT_INCLUDE, TABLE, MAX_MACS, EXIT,
	mac_of, parse_list, list_text, merge, mode_of, home_networks, nft_rules, nft_check,
	parse_neigh, cut_list, parse_state, waiting, enable_ops
};
