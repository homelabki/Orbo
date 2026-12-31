// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The "Orange (France)" profile of a wired uplink (#425): the router takes the Livebox's place for Internet
// access. EXPERIMENTAL: made from what users of lafibre.info published, never tried on a line by us.
//
//   network.<uplink>       proto dhcp on VLAN 832, with the options a Livebox sends
//   network.<uplink>6      proto dhcpv6 on the same device (a prefix, no address)
//   network.orbo_dev_…     the VLAN device: the Livebox's MAC address, 802.1p map 6:6 (orbo.uplinkdev)
//   orbo.provider_<uplink> provider, login, and what the options above were before (`v4_…`, `v6_…`)
//
// Priority: DHCP, ARP and neighbour discovery leave with 802.1p 6 and everything else with 0 and DSCP 0. The
// map only knows priority 6, which nft_ruleset() (netdev egress hook, loaded by /usr/libexec/orbo-orange)
// gives to those packets: traffic that skips the hook (hardware offload) leaves with 0.
//
// The authentication value is made once from the login and password, then sent as it is: the password is not
// stored. The value is as secret as the password: it is only in network.<uplink>.sendopts.
//
// No I/O and no native modules. Installed as /usr/share/ucode/orbo/orange.uc, imported as 'orbo.orange'.

'use strict';

import * as U from 'orbo.uciops';

const PROVIDER = 'orange';
const VLAN = 832;
const EGRESS = ['6:6'];

const VENDOR = 'sagem';
const USER_CLASS = 'FSVDSL_livebox.Internet.softathome.Livebox6';

/** DHCPv6 options 16 and 17: enterprise 1038 "sagem", enterprise 1368 "IPV6_REQUESTED". */
const VENDOR_CLASS6 = '0000040e0005736167656d';
const VENDOR_OPTS6 = '000005580006000e495056365f524551554553544544';

const V4_OPTIONS = ['clientid', 'sendclientid', 'vendorid', 'hostname', 'broadcast', 'norelease', 'reqopts', 'defaultreqopts',
	'sendopts', 'classlessroute', 'iface6rd', 'ipaddr'];
const V6_OPTIONS = ['proto', 'disabled', 'reqaddress', 'reqprefix', 'clientid', 'sendclientid', 'norelease', 'reqopts',
	'defaultreqopts', 'noclientfqdn', 'noacceptreconfig', 'skpriority', 'sendopts', 'userclass', 'vendorclass'];

const LOGIN = /^fti\/[!-~]+$/;
const PASSWORD = /^[!-~]+$/;

const state_of = (id) => `provider_${id}`;

/** Uplink `id` uses the profile (`orbo.provider_<id>`). `get`: (config, section) → section. */
function active(get, id) {
	return U.opt(get('orbo', state_of(id)), 'provider') == PROVIDER;
}

const from = (cfg) => (config, name) => cfg?.[config]?.[name];

/* ── authentication ──────────────────────────────────────────────────── */

const MD5_SHIFT = [[7, 12, 17, 22], [5, 9, 14, 20], [4, 11, 16, 23], [6, 10, 15, 21]];
const MD5_K = [
	0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
	0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
	0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
	0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
	0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
	0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
	0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
	0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
];
const M32 = 0xffffffff;

/**
 * MD5 of a string, as 32 hex digits (RFC 1321): what Orange's protocol asks for, not a choice. A stock image has
 * no digest module for ucode, and md5sum would need the password in a file or on a command line.
 */
function md5(s) {
	const n = length(s), bytes = [];

	for (let i = 0; i < n; i++)
		push(bytes, ord(s, i));

	push(bytes, 0x80);

	while (length(bytes) % 64 != 56)
		push(bytes, 0);

	for (let i = 0; i < 8; i++)
		push(bytes, ((n * 8) >> (8 * i)) & 0xff);

	const st = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476];

	for (let at = 0; at < length(bytes); at += 64) {
		const w = [];
		let a = st[0], b = st[1], c = st[2], d = st[3];

		for (let i = 0; i < 16; i++) {
			const o = at + 4 * i;

			push(w, bytes[o] | (bytes[o + 1] << 8) | (bytes[o + 2] << 16) | (bytes[o + 3] << 24));
		}

		for (let i = 0; i < 64; i++) {
			const round = i >> 4;
			let f, g;

			if (round == 0) {
				f = (b & c) | ((b ^ M32) & d);
				g = i;
			}
			else if (round == 1) {
				f = (d & b) | ((d ^ M32) & c);
				g = (5 * i + 1) % 16;
			}
			else if (round == 2) {
				f = b ^ c ^ d;
				g = (3 * i + 5) % 16;
			}
			else {
				f = c ^ (b | (d ^ M32));
				g = (7 * i) % 16;
			}

			const x = (a + f + MD5_K[i] + w[g]) & M32, r = MD5_SHIFT[round][i % 4];

			a = d;
			d = c;
			c = b;
			b = (b + (((x << r) | (x >> (32 - r))) & M32)) & M32;
		}

		st[0] = (st[0] + a) & M32;
		st[1] = (st[1] + b) & M32;
		st[2] = (st[2] + c) & M32;
		st[3] = (st[3] + d) & M32;
	}

	let out = '';

	for (let v in st)
		for (let i = 0; i < 4; i++)
			out += sprintf('%02x', (v >> (8 * i)) & 0xff);

	return out;
}

const SALT_CHARS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

/**
 * The value of DHCPv4 option 90 and DHCPv6 option 11, as hex. `random`: 17 random bytes (the identifier and
 * the salt). Each length counts its own two bytes of header.
 */
function auth_value(login, password, random) {
	let s = '';

	for (let i = 0; i < 17; i++)
		s += substr(SALT_CHARS, ord(random, i) % length(SALT_CHARS), 1);

	const id = substr(s, 0, 1), salt = substr(s, 1);

	return '0000000000000000000000' + '1a0900000558010341' +
		sprintf('01%02x', length(login) + 2) + hexenc(login) +
		'3c12' + hexenc(salt) +
		'0313' + hexenc(id) + md5(id + password + salt);
}

/** The value in use for uplink `id`, or null. */
function stored_auth(cfg, id) {
	if (!active(from(cfg), id))
		return null;

	for (let o in U.list(cfg?.network?.[id], 'sendopts'))
		if (match(o, /^90:[0-9a-f]+$/))
			return substr(o, 3);

	return null;
}

/* ── settings ────────────────────────────────────────────────────────── */

/** `WizardUplink.orange` of uplink `id` (never the password), or null. `mac`: orbo.uplinkdev mac_of. */
function read(cfg, id, mac) {
	if (!active(from(cfg), id))
		return null;

	return { username: U.opt(cfg.orbo[state_of(id)], 'login') ?? '', macaddr: mac ?? '' };
}

/** Field errors [[field, code]]. The password may be left out while the login does not change. */
function errors(o, cfg, id, valid_mac) {
	const out = [];

	if (type(o) != 'object')
		return [['orange', 'bad-value']];

	const login = o.username, pw = o.password;

	if (type(login) != 'string' || !length(login))
		push(out, ['orange.username', 'required']);
	else if (length(login) > 64)
		push(out, ['orange.username', 'too-long']);
	else if (!match(login, LOGIN))
		push(out, ['orange.username', 'bad-value']);

	if (pw == null || pw === '') {
		if (stored_auth(cfg, id) == null || read(cfg, id)?.username != login)
			push(out, ['orange.password', 'required']);
	}
	else if (type(pw) != 'string' || !match(pw, PASSWORD))
		push(out, ['orange.password', 'bad-value']);
	else if (length(pw) > 64)
		push(out, ['orange.password', 'too-long']);

	if (o.macaddr == null || o.macaddr === '')
		push(out, ['orange.macaddr', 'required']);
	else if (!valid_mac(o.macaddr))
		push(out, ['orange.macaddr', 'bad-value']);

	return out;
}

function v4_values(mac, auth) {
	return {
		clientid: `01${mac}`,
		sendclientid: '',
		vendorid: VENDOR,
		hostname: '*',	// netifd: send none
		broadcast: '1',
		norelease: '',
		reqopts: '1 3 6 15 28 51 58 59 90 119 125',
		defaultreqopts: '0',
		sendopts: [`77:${sprintf('%02x', length(USER_CLASS))}${hexenc(USER_CLASS)}`, `90:${auth}`],
		classlessroute: '0',
		iface6rd: '0',
		ipaddr: '',
	};
}

/**
 * Option 11 is not in `reqopts`: RFC 8415 does not allow it there, and odhcp6c leaves it out anyway. It adds
 * the length of the user class (15) itself; the other options are hex.
 */
function v6_values(mac, auth) {
	return {
		proto: 'dhcpv6',
		reqaddress: 'none',
		reqprefix: 'auto',
		clientid: `00030001${mac}`,
		sendclientid: '',
		norelease: '',
		reqopts: '17 23 24',
		defaultreqopts: '0',
		noclientfqdn: '1',
		noacceptreconfig: '1',
		skpriority: '6',
		sendopts: [`11:${auth}`, `15:${USER_CLASS}`, `16:${VENDOR_CLASS6}`, `17:${VENDOR_OPTS6}`],
		userclass: '',
		vendorclass: '',
	};
}

/**
 * Turns uplink `id` (its proto and device already set) into an Orange line, in builder `b`. `o`: { username,
 * macaddr, auth }; without `auth` the stored value stays. True when `network.<id>6` was added.
 */
function apply_ops(b, id, device, o) {
	const six = `${id}6`, name = state_of(id);
	const mac = lc(replace(o.macaddr, /:/g, ''));
	const auth = o.auth ?? stored_auth(b.cfg, id);
	const first = !active(b.section, id);
	const v6 = v6_values(mac, auth);
	let added = false;

	if (first) {
		const saved = { provider: PROVIDER, login: o.username }, v4 = b.now('network', id), old6 = b.now('network', six);

		for (let k in V4_OPTIONS)
			saved[`v4_${k}`] = v4?.[k];

		if (old6 == null)
			saved.v6_added = '1';
		else {
			for (let k in V6_OPTIONS)
				saved[`v6_${k}`] = old6[k];

			// The wan device itself follows the uplink; an alias (`@wan`) is put back.
			if (substr(U.opt(old6, 'device') ?? '', 0, 1) == '@')
				saved.v6_device = old6.device;
		}

		b.ensure('orbo', 'provider', name, saved);
		added = old6 == null;
		v6.disabled = '';
	}
	else
		b.set('orbo', name, { login: o.username });

	b.set('network', id, v4_values(mac, auth));

	if (first || b.has('network', six))
		b.ensure('network', 'interface', six, { ...v6, device });

	return added;
}

/** Back to what the uplink was before the profile. True when `network.<id>6` (added by it) was removed. */
function leave_ops(b, id) {
	const name = state_of(id), six = `${id}6`;

	if (!active(b.section, id))
		return false;

	const saved = b.now('orbo', name), v4 = {}, v6 = {};
	const added = U.opt(saved, 'v6_added') == '1';

	for (let k in V4_OPTIONS)
		v4[k] = saved[`v4_${k}`] ?? '';

	b.set('network', id, v4);

	if (added)
		b.remove('network', six);
	else if (b.has('network', six)) {
		for (let k in V6_OPTIONS)
			v6[k] = saved[`v6_${k}`] ?? '';

		if (saved.v6_device != null)
			v6.device = saved.v6_device;

		b.set('network', six, v6);
	}

	b.remove('orbo', name);
	return added;
}

/* ── priority ────────────────────────────────────────────────────────── */

const table_of = (id) => `orbo_orange_${id}`;

/** The nftables rules for `device`; loading them again replaces them. */
function nft_ruleset(id, device) {
	const t = `table netdev ${table_of(id)}`;

	return `${t}
delete ${t}
${t} {
	chain egress {
		type filter hook egress device "${device}" priority 0; policy accept;
		meta protocol arp meta priority set 0:6 accept
		udp sport 68 udp dport 67 meta priority set 0:6 accept
		udp sport 546 udp dport 547 meta priority set 0:6 accept
		ip6 hoplimit 255 icmpv6 type { nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert } meta priority set 0:6 accept
		meta priority set 0:0
		ip dscp != cs0 ip dscp set cs0
		ip6 dscp != cs0 ip6 dscp set cs0
	}
}
`;
}

/** Checked with `nft -c`: does this kernel have the egress hook? */
const NFT_PROBE = 'table netdev orbo_orange_probe { chain egress { type filter hook egress device "lo" priority 0; }; }\n';

/** { wan: "eth1.832" }: the uplinks that need the rules, from the committed `orbo` and `network`. */
function lines_of(cfg) {
	const out = {};

	for (let id in ['wan', 'wan2']) {
		const s = cfg?.network?.[id];

		if (active(from(cfg), id) && U.opt(s, 'disabled') != '1' && match(U.opt(s, 'device') ?? '', /^[A-Za-z0-9._-]+$/))
			out[id] = s.device;
	}

	return out;
}

/* ── refusal ─────────────────────────────────────────────────────────── */

/** Orange gives a line it refuses an address in 172.19.0.0/16. */
function refused(address) {
	return type(address) == 'string' && substr(address, 0, 7) == '172.19.';
}

/**
 * The return code ("0201") in the hex of DHCPv4 option 125 or DHCPv6 option 17, or null. The layout is only
 * known from forum posts: `000100`, the code, then five times ff. Anything else is not guessed at.
 */
function code_of(raw) {
	const m = type(raw) == 'string' ? match(lc(raw), /000100([0-9]{4})ffffffffff/) : null;

	return m ? m[1] : null;
}

export {
	PROVIDER, VLAN, EGRESS, USER_CLASS, active, md5, auth_value, stored_auth, read, errors, apply_ops, leave_ops,
	table_of, nft_ruleset, NFT_PROBE, lines_of, refused, code_of
};
