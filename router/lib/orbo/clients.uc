// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the client inventory (`orbo.clients`, router/ucode/orbo-clients.uc): parsers for
// what the router knows about its clients, the merge into one list, the change sets for fixed IPs,
// blocking and speed limits, and the Wake-on-LAN packet. No I/O here: the plugin reads files and
// ubus and passes plain values in, so router/tests/unit can drive everything on the host.

'use strict';

/* ── MAC and IPv4 helpers ────────────────────────────────────────────── */

/** "aa-bb-cc-dd-ee-ff", "aabb.ccdd.eeff", "AABBCCDDEEFF" → "AA:BB:CC:DD:EE:FF"; null if not a MAC. */
function norm_mac(s) {
	if (type(s) != 'string')
		return null;

	const hex = uc(replace(trim(s), /[:.-]/g, ''));

	if (!match(hex, /^[0-9A-F]{12}$/))
		return null;

	const parts = [];

	for (let i = 0; i < 12; i += 2)
		push(parts, substr(hex, i, 2));

	const mac = join(':', parts);

	return (mac == '00:00:00:00:00:00' || mac == 'FF:FF:FF:FF:FF:FF') ? null : mac;
}

/** "AA:BB:…" → "aabbccddeeff" (section names, file names). */
function mac12(mac) {
	return lc(replace(mac, /:/g, ''));
}

/** Locally administered (randomised "private" addresses of phones, VMs) or multicast. */
function is_random(mac) {
	return (hex(substr(mac, 0, 2)) & 2) != 0;
}

/** "192.168.1.5" → 32-bit integer, null if not a dotted quad. */
function ip4(s) {
	const m = type(s) == 'string' ? match(s, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/) : null;

	if (!m)
		return null;

	let n = 0;

	for (let i = 1; i <= 4; i++) {
		const b = +m[i];

		if (b > 255 || (length(m[i]) > 1 && substr(m[i], 0, 1) == '0'))
			return null;

		n = n * 256 + b;
	}

	return n;
}

function ip4_str(n) {
	return sprintf('%d.%d.%d.%d', (n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255);
}

function netmask(bits) {
	return bits <= 0 ? 0 : (0xffffffff << (32 - bits)) & 0xffffffff;
}

function in_subnet(ip, address, bits) {
	const a = ip4(ip), b = ip4(address);

	return a != null && b != null && (a & netmask(bits)) == (b & netmask(bits));
}

/** Subnet broadcast address of address/bits. */
function broadcast(address, bits) {
	const a = ip4(address);

	return a == null ? null : ip4_str((a | (~netmask(bits) & 0xffffffff)) & 0xffffffff);
}

/* ── OUI vendor table (router/lib/orbo/oui.uc, scripts/gen-oui.py) ───── */

const ALPHABET = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_';

/** Decodes the generated table into [{ name, prefixes: [sorted ints] }]. */
function oui_decode(table) {
	const idx = {};

	for (let i = 0; i < 64; i++)
		idx[substr(ALPHABET, i, 1)] = i;

	const out = [];

	for (let line in table ?? []) {
		const bar = index(line, '|');

		if (bar < 1)
			continue;

		const prefixes = [];
		let n = 0, prev = 0;

		for (let i = bar + 1; i < length(line); i++) {
			const v = idx[substr(line, i, 1)];

			if (v == null)
				break;

			n = n * 32 + (v & 31);

			if (v < 32) {
				prev += n;
				push(prefixes, prev);
				n = 0;
			}
		}

		push(out, { name: substr(line, 0, bar), prefixes });
	}

	return out;
}

function bsearch(list, v) {
	let lo = 0, hi = length(list) - 1;

	while (lo <= hi) {
		const mid = (lo + hi) >> 1;

		if (list[mid] == v)
			return true;

		if (list[mid] < v)
			lo = mid + 1;
		else
			hi = mid - 1;
	}

	return false;
}

/** Vendor display name for a MAC from a decoded table, null when unknown or randomised. */
function vendor(decoded, mac) {
	if (!mac || is_random(mac))
		return null;

	const p = hex(replace(substr(mac, 0, 8), /:/g, ''));

	for (let v in decoded)
		if (bsearch(v.prefixes, p))
			return v.name;

	return null;
}

/* ── parsers ─────────────────────────────────────────────────────────── */

/** /proc/net/arp → [{ ip, mac, device, complete }]. */
function parse_arp(text) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) < 6 || f[0] == 'IP')
			continue;

		const mac = norm_mac(f[3]);

		if (!mac || ip4(f[0]) == null)
			continue;

		push(out, { ip: f[0], mac, device: f[5], complete: (hex(f[2]) & 2) != 0 });
	}

	return out;
}

/** dnsmasq lease file (fallback when luci-rpc is missing) → [{ expires, mac, ip, hostname }], expires = Unix time or 0. */
function parse_leases(text) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);
		const mac = length(f) >= 4 ? norm_mac(f[1]) : null;

		if (!mac || ip4(f[2]) == null)
			continue;

		push(out, { expires: +f[0], mac, ip: f[2], hostname: f[3] != '*' ? f[3] : null });
	}

	return out;
}

/**
 * Linux bridge forwarding database (/sys/class/net/<bridge>/brforward, struct __fdb_entry, 16 bytes
 * each: mac[6], port_no u8, is_local u8, ageing u32, port_hi u8, pad u8, unused u16) → { mac: { port, local } }.
 */
function parse_fdb(bytes) {
	const out = {};

	if (type(bytes) != 'string')
		return out;

	for (let off = 0; off + 16 <= length(bytes); off += 16) {
		const b = [];

		for (let i = 0; i < 6; i++)
			push(b, sprintf('%02X', ord(bytes, off + i)));

		const mac = join(':', b);
		const port = ord(bytes, off + 6) | (ord(bytes, off + 12) << 8);
		const local = ord(bytes, off + 7) != 0;

		// A MAC can appear once per VLAN; a non-local entry wins.
		if (!out[mac] || out[mac].local)
			out[mac] = { port, local };
	}

	return out;
}

/**
 * Interfaces joined by an enabled relayd pseudo-bridge (`proto relay`, bridge mode #232), from the
 * `network` UCI config: [names], e.g. ['lan', 'wwan'].
 */
function relayed_networks(network) {
	const out = [];

	for (let name, s in network ?? {}) {
		if (s?.['.type'] != 'interface' || s.proto != 'relay' || s.disabled == '1')
			continue;

		for (let n in (type(s.network) == 'array' ? s.network : split(s.network ?? '', /[ \t]+/)))
			if (n && index(out, n) < 0)
				push(out, n);
	}

	return out;
}

/**
 * Client-side networks from `network.interface dump`: static IPv4 interfaces except loopback. In
 * bridge mode (`relayed`, see relayed_networks) the devices on the LAN ports get addresses from the
 * upstream box, on the network of the relayed uplink (a DHCP client): that one counts too, marked
 * `relayed` and named after the static network it is relayed to (#316).
 */
function client_networks(dump, relayed) {
	const out = [], up = [];
	const joined = (n) => index(relayed ?? [], n) >= 0;
	let home = null;

	for (let i in dump?.interface ?? []) {
		if (i.interface == 'loopback' || !i.up)
			continue;

		if (i.proto == 'static') {
			if (joined(i.interface))
				home ??= i.interface;

			for (let a in i['ipv4-address'] ?? [])
				push(out, { name: i.interface, device: i.l3_device ?? i.device, address: a.address, mask: a.mask });
		}
		else if (joined(i.interface) && i.proto != 'relay')
			push(up, i);
	}

	for (let i in up)
		for (let a in i['ipv4-address'] ?? [])
			push(out, {
				name: home ?? i.interface, device: i.l3_device ?? i.device, address: a.address, mask: a.mask,
				relayed: true,
			});

	return out;
}

function network_of(nets, ip) {
	for (let n in nets)
		if (in_subnet(ip, n.address, n.mask))
			return n;

	return null;
}

/** `network.wireless status` → { ifname: { band, ssid, mode, networks } }. */
function radios(status) {
	const out = {};

	for (let radio, r in status ?? {})
		for (let i in r?.interfaces ?? []) {
			if (i.ifname)
				out[i.ifname] = {
					band: r.config?.band,
					ssid: i.config?.ssid,
					mode: i.config?.mode,
					networks: i.config?.network ?? [],
				};

			// Wi-Fi passwords (#392): devices whose password leads elsewhere are on an interface of their own.
			for (let v in i.vlans ?? [])
				if (v.ifname)
					out[v.ifname] = { band: r.config?.band, ssid: i.config?.ssid, mode: 'ap', networks: v.config?.network ?? [] };
		}

	return out;
}

function as_list(v) {
	if (type(v) == 'array')
		return v;

	return type(v) == 'string' ? split(trim(v), /[ \t]+/) : [];
}

/** dhcp `host` sections → [{ section, macs, ip, name }]. */
function static_hosts(dhcp) {
	const out = [];

	for (let name, s in dhcp ?? {}) {
		if (s['.type'] != 'host')
			continue;

		const macs = filter(map(as_list(s.mac), norm_mac), (m) => m);

		if (length(macs))
			push(out, { section: name, macs, ip: ip4(s.ip) != null ? s.ip : null, name: s.name });
	}

	return out;
}

/** True for a firewall rule that always refuses a device's traffic (no schedule, enabled). */
function is_block_rule(s) {
	return s['.type'] == 'rule' && s.enabled != '0' && (s.target == 'REJECT' || s.target == 'DROP') &&
		s.src_mac != null && s.dest != null && s.dest_ip == null && s.dest_port == null &&
		s.weekdays == null && s.monthdays == null && s.start_time == null && s.stop_time == null &&
		s.start_date == null && s.stop_date == null && (s.proto == null || s.proto == 'all');
}

/** Blocking rules → { mac: [{ section, macs }] }. */
function block_rules(firewall) {
	const out = {};

	for (let name, s in firewall ?? {}) {
		if (!is_block_rule(s))
			continue;

		const macs = filter(map(as_list(s.src_mac), norm_mac), (m) => m);

		for (let m in macs)
			push(out[m] ??= [], { section: name, macs });
	}

	return out;
}

const LIMIT_DIR = '/etc/orbo/limits';
const LIMIT_PREFIX = 'orbo_limit_';
const BLOCK_PREFIX = 'orbo_block_';
const HOST_PREFIX = 'orbo_';

/** "/etc/orbo/limits/<mac12>-<ip hex>-<down>-<up>.nft" → { down, up } in kbit/s (0 = none). */
function parse_limit_path(path) {
	const m = match(path ?? '', /\/([0-9a-f]{12})-([0-9a-f]{8})-([0-9]+)-([0-9]+)\.nft$/);

	return m ? { mac12: m[1], down: +m[3], up: +m[4] } : null;
}

/** Orbo speed-limit includes → { mac12: { section, down, up } }. */
function limit_includes(firewall) {
	const out = {};

	for (let name, s in firewall ?? {}) {
		if (s['.type'] != 'include' || substr(name, 0, length(LIMIT_PREFIX)) != LIMIT_PREFIX || s.enabled == '0')
			continue;

		const l = parse_limit_path(s.path);

		if (l)
			out[l.mac12] = { section: name, down: l.down, up: l.up };
	}

	return out;
}

/* ── merge ───────────────────────────────────────────────────────────── */

const MAX_NAME = 64;

/** Copy of o without null members. */
function clean(o) {
	const r = {};

	for (let k, v in o)
		if (v != null)
			r[k] = v;

	return r;
}

/* ── access points (#346) ────────────────────────────────────────────── */

/** Makers of dedicated access points (display names of orbo/oui.uc). Not broad brands (TP-Link, Netgear). */
const AP_VENDORS = ['HPE Aruba', 'Ubiquiti', 'Ruckus', 'Meraki', 'EnGenius', 'Cambium'];
const ORBO_ROLES = ['router', 'satellite', 'ap', 'switch'];

function as_strings(v) {
	return type(v) == 'array' ? filter(v, (s) => type(s) == 'string') : type(v) == 'string' ? [v] : [];
}

/**
 * Other Orbo devices from `umdns browse` (`{ "_http._tcp": { instance: { txt, ipv4, … } } }`): their
 * web UI announcement carries the TXT `app=orbo` and, since #346, `role=router|satellite|ap|switch`.
 * → { ipv4: role } (role '' when an older Orbo does not say).
 */
function orbo_hosts(browse) {
	const out = {};

	for (let svc, insts in type(browse) == 'object' ? browse : {}) {
		if (!match(svc, /^_https?\._tcp/) || type(insts) != 'object')
			continue;

		for (let name, i in insts) {
			if (type(i) != 'object')
				continue;

			const txt = join(' ', as_strings(i.txt));

			if (!match(txt, /(^|[ "])app=orbo($|[ "])/))
				continue;

			const r = match(txt, /(^|[ "])role=([a-z]+)/);
			const role = (r && r[2] in ORBO_ROLES) ? r[2] : '';

			for (let a in as_strings(i.ipv4))
				if (ip4(a) != null && !out[a])
					out[a] = role;
		}
	}

	return out;
}

/**
 * What makes a client an access point, or null: another Orbo (umdns), a mesh peer, a maker of
 * dedicated APs, or the user's mark. `mark` false (the user unmarked it) wins over every guess.
 * link: 'wired' or 'mesh' when known.
 */
function ap_info(c, conn, port, src, v) {
	const mark = src.meta?.[c.mac]?.ap;

	if (mark === false)
		return null;

	const mesh = !!src.mesh_peers?.[c.mac] || src.radios?.[port?.device]?.mode == 'mesh';
	const link = mesh ? 'mesh' : conn?.type == 'wired' ? 'wired' : null;
	const role = c.ipv4 != null ? src.orbo?.[c.ipv4] : null;

	if (role != null)
		return clean({ kind: 'orbo', role: role || null, link });

	if (src.mesh_peers?.[c.mac])
		return clean({ kind: 'orbo', role: 'satellite', link });

	if (v in AP_VENDORS)
		return clean({ kind: 'vendor', link });

	return mark === true ? clean({ kind: 'user', link }) : null;
}

/**
 * Merges everything the router knows into one list. `src`:
 *   now          Unix time
 *   leases       [{ expires (seconds left, false = infinite), mac, ip, hostname }]  (luci-rpc getDHCPLeases)
 *   leases6      [{ mac, ip6addr, hostname }]
 *   hints        { mac: { name, ipaddrs, ip6addrs } }                              (luci-rpc getHostHints)
 *   arp          parse_arp()
 *   fdb          { bridge device: { fdb: parse_fdb(), ports: { port_no: ifname } } }
 *   stations     [{ ifname, mac, signal, inactive, connected_time, rx, tx }]       (iwinfo assoclist)
 *   radios       radios()
 *   nets         client_networks()
 *   own          { mac: true } MACs of the router itself
 *   hosts        static_hosts()
 *   blocks       block_rules()
 *   limits       limit_includes()
 *   meta         { mac: { name, first_seen, ap } }                                 (/etc/orbo/clients.json)
 *   vendor       (mac) → name | null
 *   orbo         orbo_hosts()                                                      (umdns browse, #346)
 *   mesh_peers   { mac: true } the mesh backhaul's peers                           (orbo.mesh status, #346)
 */
function merge(src) {
	const by = {};
	const nets = src.nets ?? [];

	const get = (mac, source) => {
		if (!mac || src.own?.[mac])
			return null;

		const c = by[mac] ??= { mac, ipv6: [], sources: [], _online: false };

		if (source && !(source in c.sources))
			push(c.sources, source);

		return c;
	};

	for (let l in src.leases ?? []) {
		const c = get(norm_mac(l.macaddr ?? l.mac), 'dhcp');

		if (!c)
			continue;

		c.ipv4 ??= l.ipaddr ?? l.ip;
		c.hostname ??= l.hostname || null;
		c.lease_expires = l.expires === false ? -1 : l.expires;
	}

	for (let l in src.leases6 ?? []) {
		const c = get(norm_mac(l.macaddr ?? l.mac), 'dhcp');

		if (c && l.ip6addr && !(l.ip6addr in c.ipv6))
			push(c.ipv6, l.ip6addr);

		if (c)
			c.hostname ??= l.hostname || null;
	}

	// Which bridge port each MAC was last seen on.
	const port_of = {};

	for (let br, b in src.fdb ?? {})
		for (let mac, e in b.fdb ?? {})
			if (!e.local)
				port_of[mac] = { bridge: br, device: b.ports?.[e.port] };

	const bridged = (dev) => dev in keys(src.fdb ?? {});

	for (let a in src.arp ?? []) {
		const n = a.complete ? network_of(nets, a.ip) : null;

		// Bridge mode: hosts seen on the relayed uplink itself (the box, its other devices) are not ours.
		if (!n || (n.relayed && a.device == n.device))
			continue;

		const c = get(a.mac, 'neigh');

		if (!c)
			continue;

		c.ipv4 ??= a.ip;

		// On a bridge the FDB says whether it is really there; elsewhere a complete entry is enough.
		if (!bridged(a.device) || port_of[a.mac])
			c._online = true;
	}

	for (let m, h in src.hints ?? {}) {
		const mac = norm_mac(m);

		if (!mac || !(by[mac] || port_of[mac]))
			continue;

		const c = get(mac, 'hints');

		if (!c)
			continue;

		for (let a in h.ip6addrs ?? [])
			if (!(a in c.ipv6))
				push(c.ipv6, a);

		c.hint_name = h.name;

		if (!c.ipv4)
			for (let a in h.ipaddrs ?? [])
				if (network_of(nets, a)) {
					c.ipv4 = a;
					break;
				}

		if (port_of[mac])
			c._online = true;
	}

	for (let s in src.stations ?? []) {
		const c = get(norm_mac(s.mac), 'wifi');

		if (!c)
			continue;

		const r = src.radios?.[s.ifname] ?? {};

		c._online = true;
		c._wifi = clean({
			type: 'wifi',
			band: r.band,
			ifname: s.ifname,
			ssid: r.ssid,
			signal: s.signal,
			rx_rate: s.rx?.rate,
			tx_rate: s.tx?.rate,
			rx_bytes: s.rx?.bytes,
			tx_bytes: s.tx?.bytes,
			connected_time: s.connected_time,
		});
		c._wifi_net = r.networks?.[0];
	}

	for (let h in src.hosts ?? [])
		for (let mac in h.macs) {
			const c = get(mac, 'static');

			if (!c)
				continue;

			c.fixed_ip ??= h.ip;
			c._host_name ??= h.name;
			c.ipv4 ??= h.ip;
		}

	for (let mac, rules in src.blocks ?? {}) {
		const c = get(mac, null);

		if (c)
			c.blocked = true;
	}

	for (let mac, m in src.meta ?? {}) {
		const c = by[mac] ?? ((m?.name || m?.ap != null) ? get(mac, null) : null);

		if (!c)
			continue;

		c.custom_name = m.name;
		c.first_seen = m.first_seen;
	}

	const wireless = src.radios ?? {};
	const out = [];

	for (let mac, c in by) {
		const l = src.limits?.[mac12(mac)];

		if (l)
			c.limits = clean({ down: l.down || null, up: l.up || null });

		const port = port_of[mac];
		let conn = c._wifi;

		// Still in a bridge's forwarding database: it sent something in the last few minutes.
		if (port)
			c._online = true;

		if (!conn && c._online)
			conn = port?.device && !wireless[port.device] && index(port.device, 'orbo_vx_') != 0 /* behind a mesh satellite (#367) */ ? { type: 'wired', device: port.device } : { type: 'unknown' };

		const net = (c.ipv4 ? network_of(nets, c.ipv4)?.name : null) ?? c._wifi_net;
		const v = src.vendor ? src.vendor(mac) : null;
		const mark = src.meta?.[mac]?.ap;

		push(out, clean({
			mac,
			name: c.custom_name || c._host_name || c.hostname || c.hint_name || v || mac,
			custom_name: c.custom_name,
			hostname: c.hostname ?? c.hint_name,
			vendor: v,
			random_mac: is_random(mac),
			ipv4: c.ipv4,
			ipv6: c.ipv6,
			network: net,
			online: c._online,
			connection: conn ?? { type: 'unknown' },
			lease_expires: c.lease_expires,
			fixed_ip: c.fixed_ip,
			blocked: !!c.blocked,
			limits: c.limits,
			first_seen: c.first_seen,
			sources: c.sources,
			ap: ap_info(c, conn, port, src, v),
			ap_mark: type(mark) == 'bool' ? mark : null,
		}));
	}

	return sort(out, (a, b) => {
		if (a.online != b.online)
			return a.online ? -1 : 1;

		const x = lc(a.name), y = lc(b.name);

		return x < y ? -1 : x > y ? 1 : (a.mac < b.mac ? -1 : 1);
	});
}

/** New first-seen entries for clients that are online now; null if nothing changed. Keeps at most `max` entries. */
function update_meta(meta, clients, now, max) {
	let changed = false;

	for (let c in clients)
		if (c.online && !meta[c.mac]?.first_seen) {
			meta[c.mac] = { ...(meta[c.mac] ?? {}), first_seen: now };
			changed = true;
		}

	const macs = keys(meta);

	if (length(macs) > max) {
		// Drop the oldest unnamed entries first.
		const drop = sort(filter(macs, (m) => !meta[m].name && meta[m].ap == null), (a, b) => (meta[a].first_seen ?? 0) - (meta[b].first_seen ?? 0));

		for (let i = 0; i < length(macs) - max && i < length(drop); i++)
			delete meta[drop[i]];

		changed = true;
	}

	return changed ? meta : null;
}

/* ── validation and change sets ──────────────────────────────────────── */

function check_name(name) {
	if (name == null || name == '')
		return null;

	if (type(name) != 'string')
		return 'bad-value';

	if (length(name) > MAX_NAME)
		return 'too-long';

	for (let i = 0; i < length(name); i++) {
		const b = ord(name, i);

		if (b < 32 || b == 127)
			return 'bad-value';
	}

	return null;
}

/** DNS-safe host name from a display name: "Kids iPad" → "Kids-iPad". */
function dns_name(name) {
	let s = replace(name ?? '', /[^A-Za-z0-9-]+/g, '-');

	s = replace(replace(s, /^-+/, ''), /-+$/, '');

	return length(s) ? substr(s, 0, 63) : null;
}

/**
 * Ops for a fixed address. `ip` null/'' removes it. Returns { ops, label } or { fields }.
 * client: merged client (may be null for an unknown MAC); hosts: static_hosts(); leases as for merge().
 */
function fixed_ip_ops(mac, ip, client, hosts, nets, leases) {
	// Bridge mode: the box hands out the addresses on its network, not this router (#316).
	nets = filter(nets ?? [], (x) => !x.relayed);

	const own = filter(hosts, (h) => mac in h.macs);
	const who = client?.name ?? mac;

	if (ip == null || ip == '') {
		if (!length(own) || !length(filter(own, (h) => h.ip)))
			return { fields: { ip: 'none' } };

		const ops = [];

		for (let h in own) {
			if (!h.ip)
				continue;

			if (substr(h.section, 0, length(HOST_PREFIX)) == HOST_PREFIX && length(h.macs) == 1)
				push(ops, { op: 'delete', config: 'dhcp', section: h.section });
			else
				push(ops, { op: 'delete', config: 'dhcp', section: h.section, options: ['ip'] });
		}

		return { ops, label: `Remove fixed IP for ${who}` };
	}

	if (ip4(ip) == null)
		return { fields: { ip: 'bad-value' } };

	const net = network_of(nets, ip);

	if (!net)
		return { fields: { ip: 'out-of-range' } };

	const cur = client?.ipv4 ? network_of(nets, client.ipv4) : null;

	if (cur && cur.name != net.name)
		return { fields: { ip: 'out-of-range' } };

	const n = ip4(ip), base = ip4(net.address) & netmask(net.mask), bc = ip4(broadcast(net.address, net.mask));

	if (n == base || n == bc || ip == net.address)
		return { fields: { ip: 'not-allowed' } };

	for (let h in hosts)
		if (h.ip == ip && !(mac in h.macs))
			return { fields: { ip: 'exists' } };

	for (let l in leases ?? [])
		if ((l.ipaddr ?? l.ip) == ip && norm_mac(l.macaddr ?? l.mac) != mac)
			return { fields: { ip: 'in-use' } };

	const label = `Fixed IP ${ip} for ${who}`;

	if (length(own))
		return { ops: [{ op: 'set', config: 'dhcp', section: own[0].section, values: { ip } }], label };

	const values = { mac, ip };
	const dns = dns_name(client?.custom_name ?? client?.hostname);

	if (dns)
		values.name = dns;

	return { ops: [{ op: 'add', config: 'dhcp', type: 'host', name: HOST_PREFIX + mac12(mac), values }], label };
}

/** The zone that holds the `wan` network, or "*" when there is not exactly one. */
function wan_zone(firewall) {
	const zones = [];

	for (let name, s in firewall ?? {})
		if (s['.type'] == 'zone' && ('wan' in as_list(s.network) || 'wan6' in as_list(s.network)))
			push(zones, s.name ?? name);

	return length(zones) == 1 ? zones[0] : '*';
}

function block_ops(mac, client, firewall, blocks) {
	if (length(blocks?.[mac] ?? []))
		return { fields: { mac: 'exists' } };

	const who = client?.name ?? mac;

	return {
		ops: [{ op: 'add', config: 'firewall', type: 'rule', name: BLOCK_PREFIX + mac12(mac), values: {
			name: `Orbo: block ${who}`,
			src: '*',
			dest: wan_zone(firewall),
			src_mac: mac,
			proto: 'all',
			target: 'REJECT',
		} }],
		label: `Block ${who}`,
	};
}

/** Removes every unconditional block of this MAC: Orbo's rule, or this MAC from a shared rule. */
function unblock_ops(mac, client, firewall, blocks) {
	const rules = blocks?.[mac] ?? [];

	if (!length(rules))
		return { fields: { mac: 'none' } };

	const ops = [];

	for (let r in rules) {
		const rest = filter(as_list(firewall?.[r.section]?.src_mac), (m) => norm_mac(m) != mac);

		if (length(rest))
			push(ops, { op: 'set', config: 'firewall', section: r.section, values: { src_mac: rest } });
		else
			push(ops, { op: 'delete', config: 'firewall', section: r.section });
	}

	return { ops, label: `Unblock ${client?.name ?? mac}` };
}

/** Highest accepted limit, kbit/s (10 Gbit/s). */
const LIMIT_MAX = 10000000;

/** A limit in kbit/s: 0/null = none, null for a bad value. */
function kbit(v) {
	if (v == null || v === '')
		return 0;

	return (type(v) == 'int' && v >= 0 && v <= LIMIT_MAX) ? v : null;
}

/** nftables lines of a limit (forward chain, before the established-flows rule). */
function limit_rules(mac, ip, down, up) {
	const tag = mac12(mac);
	const lines = [`# Orbo speed limit for ${mac} (${ip}), written by orbo.clients setLimits. Do not edit.`];
	// kbit/s → kbytes/s; burst of half a second.
	const rate = (k) => max(1, int(k / 8));

	if (down)
		push(lines, sprintf('ip daddr %s limit rate over %d kbytes/second burst %d kbytes drop comment "!orbo: limit %s down"',
			ip, rate(down), max(1, int(rate(down) / 2)), tag));

	if (up)
		push(lines, sprintf('ether saddr %s limit rate over %d kbytes/second burst %d kbytes drop comment "!orbo: limit %s up"',
			lc(mac), rate(up), max(1, int(rate(up) / 2)), tag));

	return join('\n', lines) + '\n';
}

/**
 * Speed limit: { ops, label, file: { path, content } } or { fields }. Each limit lives in its own
 * file named after its values, so a rollback that restores the previous `path` finds that file.
 */
function limit_ops(mac, down, up, client, limits) {
	const d = kbit(down), u = kbit(up);
	const fields = {};

	if (d == null)
		fields.down = 'out-of-range';

	if (u == null)
		fields.up = 'out-of-range';

	if (length(fields))
		return { fields };

	const who = client?.name ?? mac;
	const section = LIMIT_PREFIX + mac12(mac);
	const cur = limits?.[mac12(mac)];

	if (!d && !u) {
		if (!cur)
			return { fields: { mac: 'none' } };

		return { ops: [{ op: 'delete', config: 'firewall', section: cur.section }], label: `Remove speed limit for ${who}` };
	}

	const ip = client?.fixed_ip ?? client?.ipv4;

	if (d && ip4(ip) == null)
		return { fields: { mac: 'no-address' } };

	const path = sprintf('%s/%s-%08x-%d-%d.nft', LIMIT_DIR, mac12(mac), ip4(ip ?? '0.0.0.0'), d, u);
	const values = { type: 'nftables', position: 'chain-prepend', chain: 'forward', path, enabled: '1' };
	const mbps = (k) => sprintf('%g', k / 1000);
	const label = `Speed limit for ${who}: ${d ? mbps(d) + ' Mbps down' : 'no download limit'}, ${u ? mbps(u) + ' Mbps up' : 'no upload limit'}`;
	const ops = cur
		? [{ op: 'set', config: 'firewall', section: cur.section, values }]
		: [{ op: 'add', config: 'firewall', type: 'include', name: section, values }];

	return { ops, label, file: { path, content: limit_rules(mac, ip, d, u) } };
}

/** Wake-on-LAN magic packet: 6 × 0xFF, then the MAC 16 times. */
function magic_packet(mac) {
	const b = map(split(mac, ':'), (h) => chr(hex(h)));
	let s = '';

	for (let i = 0; i < 6; i++)
		s += chr(255);

	for (let i = 0; i < 16; i++)
		s += join('', b);

	return s;
}

export {
	norm_mac, mac12, is_random, ip4, ip4_str, in_subnet, broadcast,
	oui_decode, vendor,
	parse_arp, parse_leases, parse_fdb, relayed_networks, client_networks, network_of, radios, static_hosts,
	block_rules, is_block_rule, limit_includes, parse_limit_path, 
	merge, update_meta, check_name, dns_name, orbo_hosts, ap_info, AP_VENDORS,
	fixed_ip_ops, wan_zone, block_ops, unblock_ops, limit_ops, limit_rules, kbit, magic_packet,
	LIMIT_DIR, MAX_NAME
};
