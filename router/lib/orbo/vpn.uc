// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// WireGuard server, peers and VPN clients with policy routing (docs/api.md › orbo.vpn, #54).
// Pure logic, no I/O and no native modules (router/tests/unit/vpn.test.uc runs it on the host);
// the rpcd plugin router/ucode/orbo-vpn.uc does the I/O (uci over rpcd, `wg`, netifd) and stages
// what this module builds through `orbo.apply`. Installed as /usr/share/ucode/orbo/vpn.uc,
// imported as 'orbo.vpn'.
//
// `cfg` is { network, firewall, dhcp, orbo } as rpcd's `uci get` returns them (the caller's
// committed + staged view). Keys come in from the plugin (`wg genkey` on the router).
//
// Server (`wg0`):
//   network.wg0               proto wireguard, private_key, listen_port, addresses [<router>/<mask>]
//   network.<peer>            type wireguard_wg0: description, public_key, allowed_ips [<ip>/32]
//                             (Orbo names new peers orbo_peer_<n>; a peer's private key is never stored)
//   firewall.orbo_vpn         zone `vpn` (wg0; input ACCEPT so peers reach the router, DNS and the UI)
//   firewall.orbo_vpn_lan/_wan forwardings vpn → lan, vpn → wan
//   firewall.orbo_vpn_in      rule: UDP <listen_port> from wan (enabled 0 while the server is off)
//   firewall.orbo_lanonly_<peer> rule: the peer's address may not go to wan ("Home network only")
//   orbo.vpn_server           endpoint (host name for peer configs; else the WAN address)
//
// Clients (`orbo_vpnc<n>`, n = 1…8, table 1000 + n):
//   network.orbo_vpnc<n>      proto wireguard from an imported wg-quick file, nohostroute 1 (the
//                             outer UDP follows the router's own routing, so mwan3 failover moves it)
//   network.orbo_vpnc<n>_peer<i> type wireguard_orbo_vpnc<n>, route_allowed_ips 0
//   network.orbo_vpnc<n>_route route 0.0.0.0/0 on the tunnel in table 1000 + n (gone while it is down)
//   per device, while the client is enabled:
//     network.orbo_vpnc<n>_s<mac> rule src <ip>/32 lookup main suppress_prefixlength 0 (priority 900:
//                             LAN and other local routes still win)
//     network.orbo_vpnc<n>_t<mac> rule src <ip>/32 lookup 1000 + n (priority 901, before mwan3's 1001+)
//     firewall.orbo_vpnc<n>_k<mac> rule src * src_mac <mac> dest wan REJECT: family any with the kill
//                             switch (nothing leaks to wan when the tunnel is down), else ipv6 only
//                             (the tunnel carries IPv4; IPv6 may not bypass it)
//     dhcp.orbo_pin_<mac>     static lease pinning the address the rules match (only when the MAC
//                             has no static lease yet; removed with the device)
//   firewall.orbo_vpnc        zone `vpnc` (every client interface, masq), orbo_vpnc_lan lan → vpnc
//   orbo.orbo_vpnc<n>         type vpn_client: name, list device '<MAC>,<ip>,<kill 0|1>'

'use strict';

import * as U from 'orbo.uciops';

const SERVER = 'wg0';
const PEER_TYPE = 'wireguard_wg0';
const LABEL_SERVER = 'VPN server';
const LABEL_CLIENT = 'VPN client';
const DEFAULT_PORT = 51820;
const DEFAULT_SUBNET = '10.8.0.1/24';
const KEEPALIVE = '25';
const MAX_CLIENTS = 8;
const TABLE_BASE = 1000;
const PRIO_SUPPRESS = '900';
const PRIO_LOOKUP = '901';
/** A handshake younger than this means connected (WireGuard rekeys every 2 min, rejects after 3). */
const CONNECTED_AGE = 180;

const KEY = /^[A-Za-z0-9+\/]{42}[AEIMQUYcgkosw480]=$/;
const MAC = /^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/;
const HOST = /^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)*\.?$/;
const IPV6 = /^[0-9A-Fa-f:.]+$/;

/* ── helpers ─────────────────────────────────────────────────────────── */

function is_key(s) {
	return type(s) == 'string' && match(s, KEY) != null;
}

function is_mac(s) {
	return type(s) == 'string' && match(s, MAC) != null;
}

function mac_id(mac) {
	return lc(replace(mac, /:/g, ''));
}

function is_host(s) {
	if (type(s) != 'string' || !length(s) || length(s) > 253)
		return false;

	if (U.is_ipv4(s) || (match(s, HOST) && U.labels_fit(s, 63)))
		return true;

	return index(s, ':') >= 0 && match(s, IPV6) != null;
}

/** A display name: 1–64 characters, no control characters. */
function is_label(s) {
	return type(s) == 'string' && length(trim(s)) > 0 && length(s) <= 64 && !match(s, /[[:cntrl:]]/);
}

function is_int(v) {
	return type(v) == 'int' || (type(v) == 'string' && match(v, /^[0-9]+$/) != null);
}

function cidr_str(net) {
	return `${U.int_to_ip(U.net_of(net.address, net.mask))}/${net.mask}`;
}

function first_ipv4(list) {
	for (let a in list) {
		const c = U.parse_cidr(a);

		if (c)
			return c;
	}

	return null;
}

function strip32(a) {
	return replace(a ?? '', /\/32$/, '');
}

/* ── reading: server and peers ───────────────────────────────────────── */

function lanonly_rule(id) {
	return `orbo_lanonly_${id}`;
}

/** The server as configured, or null (no wg0, or wg0 is not WireGuard). */
function server_of(cfg) {
	const s = cfg?.network?.[SERVER];

	if (s == null || U.opt(s, 'proto') != 'wireguard')
		return null;

	const net = first_ipv4(U.list(s, 'addresses'));

	return {
		interface: SERVER,
		enabled: U.opt(s, 'disabled') != '1',
		port: +(U.opt(s, 'listen_port') ?? DEFAULT_PORT),
		address: net?.address,
		subnet: net ? cidr_str(net) : null,
		endpoint: U.opt(cfg?.orbo?.vpn_server, 'endpoint'),
		has_key: is_key(U.opt(s, 'private_key')),
	};
}

/** Peers of wg0, file order: { id, name, public_key, address, access, enabled }. */
function peers_of(cfg) {
	return map(U.sections(cfg, 'network', PEER_TYPE), (s) => ({
		id: s['.name'],
		name: U.opt(s, 'description') ?? '',
		public_key: U.opt(s, 'public_key'),
		address: strip32(U.list(s, 'allowed_ips')[0]),
		access: cfg?.firewall?.[lanonly_rule(s['.name'])] ? 'lan' : 'full',
		enabled: U.opt(s, 'disabled') != '1',
	}));
}

/** IPv4 networks of the other interfaces (subnet overlap check, "home only" AllowedIPs). */
function other_nets(cfg, except) {
	const out = {};

	for (let s in U.sections(cfg, 'network', 'interface')) {
		if (s['.name'] in except || s['.name'] == 'loopback')
			continue;

		const p = U.opt(s, 'proto');
		const c = p == 'wireguard' ? first_ipv4(U.list(s, 'addresses')) : (p == 'static' ? U.iface_cidr(s) : null);

		if (c)
			out[s['.name']] = c;
	}

	return out;
}

/* ── server: validation and ops ──────────────────────────────────────── */

/**
 * setServer arguments → null or fields. `args`: { enabled, port?, subnet?, endpoint? }.
 * The subnet is the router's address in CIDR form ("10.8.0.1/24"); a network address
 * ("10.8.0.0/24") means its first host.
 */
function validate_server(cfg, args) {
	const f = {};
	const cur = server_of(cfg);

	if (cfg?.network?.[SERVER] != null && cur == null)
		f.interface = 'exists';	// a wg0 that is not WireGuard: not ours to take over

	if (type(args?.enabled) != 'bool')
		f.enabled = 'required';

	if (args?.port != null && (!is_int(args.port) || +args.port < 1 || +args.port > 65535))
		f.port = 'out-of-range';

	if (args?.subnet != null) {
		const c = U.parse_cidr(args.subnet);

		if (!c || c.mask < 16 || c.mask > 29 || index(args.subnet, '/') < 0)
			f.subnet = 'bad-value';
		else {
			const ip = U.ip_to_int(c.address), net = U.net_of(c.address, c.mask);

			if (ip == net + U.block(c.mask) - 1)
				f.subnet = 'bad-value';
			else {
				for (let n, o in other_nets(cfg, [SERVER]))
					if (U.overlaps(c, o))
						f.subnet = 'not-allowed';

				const peers = peers_of(cfg);

				if (!f.subnet && length(peers) && cur?.subnet != null && cidr_str(c) != cur.subnet)
					f.subnet = 'not-allowed';	// existing peer configs carry their address
			}
		}
	}

	if (args?.endpoint != null && args.endpoint != '' && !is_host(args.endpoint))
		f.endpoint = 'bad-value';

	return length(f) ? f : null;
}

function router_addr(subnet) {
	const c = U.parse_cidr(subnet);
	const net = U.net_of(c.address, c.mask);

	return U.ip_to_int(c.address) == net ? `${U.int_to_ip(net + 1)}/${c.mask}` : `${c.address}/${c.mask}`;
}

/** Ops for setServer. `private_key` is a new key, only used when wg0 has none. */
function server_ops(cfg, args, private_key) {
	const b = U.builder(cfg);
	const cur = server_of(cfg);
	const port = `${+(args.port ?? cur?.port ?? DEFAULT_PORT)}`;
	const addr = args.subnet != null ? router_addr(args.subnet)
		: (cur?.address ? `${cur.address}/${split(cur.subnet, '/')[1]}` : DEFAULT_SUBNET);
	const v = { proto: 'wireguard', listen_port: port, addresses: [addr], disabled: args.enabled ? '' : '1' };

	if (!cur?.has_key)
		v.private_key = private_key;

	b.ensure('network', 'interface', SERVER, v);

	const zone = cfg?.firewall?.orbo_vpn;

	b.ensure('firewall', 'zone', 'orbo_vpn', {
		name: 'vpn', network: uniq([...U.list(zone, 'network'), SERVER]),
		input: 'ACCEPT', output: 'ACCEPT', forward: 'REJECT',
	});
	b.ensure('firewall', 'forwarding', 'orbo_vpn_lan', { src: 'vpn', dest: 'lan' });
	b.ensure('firewall', 'forwarding', 'orbo_vpn_wan', { src: 'vpn', dest: 'wan' });
	b.ensure('firewall', 'rule', 'orbo_vpn_in', {
		name: 'Allow-Orbo-VPN', src: 'wan', proto: 'udp', dest_port: port, target: 'ACCEPT',
		enabled: args.enabled ? '' : '0',
	});

	if (args.endpoint != null)
		b.ensure('orbo', 'vpn', 'vpn_server', { endpoint: args.endpoint });

	// A new subnet re-addresses the "home only" rules (only possible without peers, so none).
	return b.ops();
}

/* ── peers ───────────────────────────────────────────────────────────── */

function free_peer_id(cfg) {
	for (let n = 1; ; n++)
		if (cfg?.network?.[`orbo_peer_${n}`] == null)
			return `orbo_peer_${n}`;
}

/** Lowest free host address of the server subnet (not the router), or null when full. */
function free_address(cfg) {
	const srv = server_of(cfg);

	if (!srv?.subnet)
		return null;

	const c = U.parse_cidr(srv.subnet);
	const net = U.net_of(c.address, c.mask), last = net + U.block(c.mask) - 1;
	const used = { [srv.address]: true };

	for (let p in peers_of(cfg))
		used[p.address] = true;

	for (let n = net + 1; n < last; n++)
		if (!used[U.int_to_ip(n)])
			return U.int_to_ip(n);

	return null;
}

/** addPeer arguments → null or fields. */
function validate_peer(cfg, args, adding) {
	const f = {};

	if (adding && server_of(cfg) == null)
		f.server = 'not-found';

	if (!adding && (type(args?.id) != 'string' || cfg?.network?.[args.id]?.['.type'] != PEER_TYPE))
		f.id = 'not-found';

	if ((adding || args?.name != null) && !is_label(args?.name))
		f.name = args?.name == null ? 'required' : 'bad-value';

	if (args?.access != null && !(args.access in ['full', 'lan']))
		f.access = 'bad-value';

	if (args?.enabled != null && type(args.enabled) != 'bool')
		f.enabled = 'bad-value';

	if (adding && !f.server && free_address(cfg) == null)
		f.server = 'too-many';

	return length(f) ? f : null;
}

function lanonly_ops(b, id, name, address, lan) {
	if (lan)
		b.ensure('firewall', 'rule', lanonly_rule(id), {
			name: `Orbo VPN home only: ${name}`, src: 'vpn', src_ip: address, dest: 'wan', target: 'REJECT',
		});
	else
		b.remove('firewall', lanonly_rule(id));
}

/** { id, address, ops } for a new peer with public key `public_key`. */
function add_peer_ops(cfg, args, public_key) {
	const b = U.builder(cfg);
	const id = free_peer_id(cfg), address = free_address(cfg);

	b.ensure('network', PEER_TYPE, id, {
		description: trim(args.name), public_key, allowed_ips: [`${address}/32`],
	});
	lanonly_ops(b, id, trim(args.name), address, args.access == 'lan');

	return { id, address, ops: b.ops() };
}

function update_peer_ops(cfg, args) {
	const b = U.builder(cfg);
	const p = filter(peers_of(cfg), (x) => x.id == args.id)[0];
	const name = args.name != null ? trim(args.name) : p.name;
	const v = {};

	if (args.name != null)
		v.description = name;

	if (args.enabled != null)
		v.disabled = args.enabled ? '' : '1';

	b.set('network', p.id, v);

	const lan = (args.access ?? p.access) == 'lan';

	if (lan != (p.access == 'lan') || (lan && args.name != null))
		lanonly_ops(b, p.id, name, p.address, lan);

	return b.ops();
}

/** A new key pair for peer `id` (`renewPeer`): only its public key changes. */
function renew_peer_ops(cfg, id, public_key) {
	const b = U.builder(cfg);

	b.set('network', id, { public_key });

	return b.ops();
}

function remove_peer_ops(cfg, id) {
	const b = U.builder(cfg);

	b.remove('network', id);
	b.remove('firewall', lanonly_rule(id));

	return b.ops();
}

function bracket(host) {
	return index(host, ':') >= 0 ? `[${host}]` : host;
}

/**
 * wg-quick text for a new peer's device. `lan` lists the home networks for "Home network only";
 * `endpoint` is the host the device dials (orbo.vpn_server.endpoint, else the WAN address).
 */
function peer_config(srv, peer, private_key, server_public, endpoint, lan) {
	const allowed = peer.access == 'lan' ? join(', ', uniq([srv.subnet, ...lan])) : '0.0.0.0/0, ::/0';

	return join('\n', [
		'[Interface]',
		`PrivateKey = ${private_key}`,
		`Address = ${peer.address}/32`,
		`DNS = ${srv.address}`,
		'',
		'[Peer]',
		`PublicKey = ${server_public}`,
		`Endpoint = ${bracket(endpoint)}:${srv.port}`,
		`AllowedIPs = ${allowed}`,
		`PersistentKeepalive = ${KEEPALIVE}`,
		'',
	]);
}

/** Home networks a "Home network only" peer may reach: the `lan` interface's subnet. */
function lan_subnets(cfg) {
	const c = U.iface_cidr(cfg?.network?.lan);

	return c ? [cidr_str(c)] : [];
}

/* ── live state (`wg show all dump`) ─────────────────────────────────── */

/**
 * Peer lines of `wg show all dump`: { <iface>: { <public key>: { endpoint, handshake, rx, tx } } }.
 * Interface lines (which carry the private key) are skipped.
 */
function dump_parse(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const f = split(line, '\t');

		if (length(f) != 9)
			continue;

		out[f[0]] ??= {};
		out[f[0]][f[1]] = {
			endpoint: f[3] != '(none)' ? f[3] : null,
			handshake: +f[5],
			rx: +f[6],
			tx: +f[7],
		};
	}

	return out;
}

function live_fields(o, l, now) {
	o.connected = !!(l?.handshake && now - l.handshake < CONNECTED_AGE);

	if (l?.handshake)
		o.last_handshake = l.handshake;

	o.rx_bytes = l?.rx ?? 0;
	o.tx_bytes = l?.tx ?? 0;

	if (l?.endpoint && o.connected)
		o.remote = l.endpoint;

	return o;
}

/** VpnPeer (docs/api.md): never a private key. */
function peer_info(p, live, now) {
	return live_fields({
		id: p.id, name: p.name, address: p.address, access: p.access, enabled: p.enabled, public_key: p.public_key,
	}, live?.[p.public_key], now);
}

/* ── clients: wg-quick import ────────────────────────────────────────── */

function csv(v) {
	return filter(map(split(v, ','), (x) => trim(x)), (x) => length(x));
}

/**
 * Parses a wg-quick file → { iface: { private_key, addresses, dns, mtu? }, peers: [...] } or
 * { fields } (keys `config.interface.<option>`, `config.peer.<option>`, `config`).
 * PostUp/PreDown/Table/SaveConfig and other wg-quick-only keys are ignored (`ignored` lists them).
 */
function parse_wgquick(text) {
	const f = {};
	const iface = { addresses: [], dns: [] }, peers = [], ignored = [];
	let sec = null, peer = null, seen_iface = false;

	if (type(text) != 'string' || !length(trim(text)))
		return { fields: { config: 'required' } };

	if (length(text) > 16384)
		return { fields: { config: 'too-long' } };

	for (let raw in split(text, /\r?\n/)) {
		const line = trim(replace(raw, /[#;].*$/, ''));

		if (!length(line))
			continue;

		const h = match(line, /^\[([A-Za-z]+)\]$/);

		if (h) {
			sec = lc(h[1]);

			if (sec == 'peer')
				push(peers, peer = { allowed_ips: [] });
			else if (sec == 'interface')
				seen_iface = true;
			else
				f.config = 'bad-value';

			continue;
		}

		const kv = match(line, /^([A-Za-z]+)[ \t]*=[ \t]*(.*)$/);

		if (!kv || sec == null) {
			f.config = 'bad-value';
			continue;
		}

		const k = lc(kv[1]), v = trim(kv[2]);

		if (sec == 'interface') {
			switch (k) {
			case 'privatekey':
				if (is_key(v)) iface.private_key = v; else f['config.interface.private_key'] = 'bad-value';
				break;
			case 'address':
				for (let a in csv(v)) {
					const c4 = U.parse_cidr(index(a, '/') >= 0 ? a : `${a}/32`);

					if (c4 || match(a, /^[0-9A-Fa-f:]+(\/[0-9]{1,3})?$/))
						push(iface.addresses, index(a, '/') >= 0 ? a : (c4 ? `${a}/32` : `${a}/128`));
					else
						f['config.interface.address'] = 'bad-value';
				}
				break;
			case 'dns':
				for (let d in csv(v)) push(iface.dns, d);
				break;
			case 'mtu':
				if (is_int(v) && +v >= 1280 && +v <= 9000) iface.mtu = v; else f['config.interface.mtu'] = 'bad-value';
				break;
			case 'listenport':
				if (is_int(v) && +v >= 1 && +v <= 65535) iface.listen_port = v; else f['config.interface.listen_port'] = 'bad-value';
				break;
			default:
				push(ignored, kv[1]);
			}
		}
		else {
			switch (k) {
			case 'publickey':
				if (is_key(v)) peer.public_key = v; else f['config.peer.public_key'] = 'bad-value';
				break;
			case 'presharedkey':
				if (is_key(v)) peer.preshared_key = v; else f['config.peer.preshared_key'] = 'bad-value';
				break;
			case 'allowedips':
				for (let a in csv(v)) push(peer.allowed_ips, a);
				break;
			case 'endpoint': {
				const m = match(v, /^\[([0-9A-Fa-f:.]+)\]:([0-9]+)$/) ?? match(v, /^([^:]+):([0-9]+)$/);

				if (m && is_host(m[1]) && +m[2] >= 1 && +m[2] <= 65535) {
					peer.endpoint_host = m[1];
					peer.endpoint_port = m[2];
				}
				else
					f['config.peer.endpoint'] = 'bad-value';
				break;
			}
			case 'persistentkeepalive':
				if (v == 'off') break;
				if (is_int(v) && +v <= 65535) peer.persistent_keepalive = v; else f['config.peer.persistent_keepalive'] = 'bad-value';
				break;
			default:
				push(ignored, kv[1]);
			}
		}
	}

	if (!seen_iface)
		f['config.interface'] = 'required';
	else {
		if (iface.private_key == null)
			f['config.interface.private_key'] ??= 'required';

		if (first_ipv4(iface.addresses) == null)
			f['config.interface.address'] ??= 'required';
	}

	if (!length(peers))
		f['config.peer'] = 'required';

	for (let p in peers) {
		if (p.public_key == null)
			f['config.peer.public_key'] ??= 'required';

		if (!length(p.allowed_ips))
			f['config.peer.allowed_ips'] ??= 'required';
	}

	if (length(peers) && peers[0].endpoint_host == null)
		f['config.peer.endpoint'] ??= 'required';

	if (length(f))
		return { fields: f };

	return { iface, peers, ignored: uniq(ignored) };
}

/* ── clients: reading ────────────────────────────────────────────────── */

function client_ids(cfg) {
	const out = [];

	for (let s in U.sections(cfg, 'orbo', 'vpn_client'))
		if (match(s['.name'], /^orbo_vpnc[1-9]$/))
			push(out, s['.name']);

	return out;
}

function table_of(id) {
	return `${TABLE_BASE + +substr(id, 9)}`;
}

/** Devices of a client from orbo.<id>.device: [{ mac, ip, kill_switch }]. */
function devices_of(cfg, id) {
	const out = [];

	for (let d in U.list(cfg?.orbo?.[id], 'device')) {
		const p = split(d, ',');

		if (length(p) >= 2 && is_mac(p[0]) && U.is_ipv4(p[1]))
			push(out, { mac: uc(p[0]), ip: p[1], kill_switch: p[2] != '0' });
	}

	return out;
}

/** VPN clients: { id, name, enabled, endpoint, public_key, addresses, devices }. */
function clients_of(cfg) {
	return map(client_ids(cfg), (id) => {
		const s = cfg?.network?.[id];
		const peer = U.sections(cfg, 'network', `wireguard_${id}`)[0];
		const host = U.opt(peer, 'endpoint_host');

		return {
			id,
			name: U.opt(cfg.orbo[id], 'name') ?? id,
			enabled: s != null && U.opt(s, 'disabled') != '1',
			endpoint: host ? `${bracket(host)}:${U.opt(peer, 'endpoint_port') ?? DEFAULT_PORT}` : null,
			public_key: U.opt(peer, 'public_key'),
			addresses: U.list(s, 'addresses'),
			table: +table_of(id),
			devices: devices_of(cfg, id),
		};
	});
}

function client_info(c, live, now) {
	const o = { ...c };

	delete o.public_key;
	delete o.table;

	return live_fields(o, live?.[c.id]?.[c.public_key], now);
}

/* ── clients: validation and ops ─────────────────────────────────────── */

function free_client_id(cfg) {
	for (let n = 1; n <= MAX_CLIENTS; n++) {
		const id = `orbo_vpnc${n}`;

		if (cfg?.network?.[id] == null && cfg?.orbo?.[id] == null)
			return id;
	}

	return null;
}

/** Static lease (dhcp host) of `mac`, or null. */
function host_of(cfg, mac) {
	for (let s in U.sections(cfg, 'dhcp', 'host'))
		for (let m in U.list(s, 'mac'))
			if (uc(m) == uc(mac))
				return s;

	return null;
}

/**
 * Devices argument → { devices: [{ mac, ip, kill_switch }] } or { fields }. The address comes from
 * the argument, else the MAC's static lease, else its current DHCP lease (`leases`: MAC → ip).
 */
function resolve_devices(cfg, id, list_, leases) {
	const f = {}, out = [], seen = {};

	if (type(list_) != 'array')
		return { fields: { devices: 'bad-value' } };

	if (length(list_) > 64)
		return { fields: { devices: 'too-many' } };

	const taken = {};

	for (let c in clients_of(cfg))
		if (c.id != id)
			for (let d in c.devices)
				taken[d.mac] = true;

	for (let i = 0; i < length(list_); i++) {
		const d = list_[i], p = `devices.${i}`;

		if (type(d) != 'object' || !is_mac(d.mac)) {
			f[`${p}.mac`] = 'bad-value';
			continue;
		}

		const mac = uc(d.mac);

		if (seen[mac] || taken[mac]) {
			f[`${p}.mac`] = 'exists';
			continue;
		}

		seen[mac] = true;

		if (d.kill_switch != null && type(d.kill_switch) != 'bool')
			f[`${p}.kill_switch`] = 'bad-value';

		let ip = d.ip;

		if (ip != null && !U.is_ipv4(ip)) {
			f[`${p}.ip`] = 'bad-value';
			continue;
		}

		const host = host_of(cfg, mac);

		if (host && U.opt(host, 'ip') != null && U.is_ipv4(U.opt(host, 'ip')))
			ip = U.opt(host, 'ip');	// the static lease wins: it is the address the device gets

		ip ??= leases?.[lc(mac)];

		if (ip == null) {
			f[`${p}.ip`] = 'required';
			continue;
		}

		push(out, { mac, ip, kill_switch: d.kill_switch !== false });
	}

	return length(f) ? { fields: f } : { devices: out };
}

/** wg-quick parse → network ops for client `id` (interface and peers). */
function import_ops(b, id, name, parsed, enabled) {
	const v = {
		proto: 'wireguard', private_key: parsed.iface.private_key, addresses: parsed.iface.addresses,
		nohostroute: '1', disabled: enabled ? '' : '1',
	};

	if (parsed.iface.mtu)
		v.mtu = parsed.iface.mtu;

	if (parsed.iface.listen_port)
		v.listen_port = parsed.iface.listen_port;

	b.ensure('network', 'interface', id, v);

	for (let i = 0; i < length(parsed.peers); i++) {
		const p = parsed.peers[i];

		b.ensure('network', `wireguard_${id}`, `${id}_peer${i + 1}`, {
			description: name, public_key: p.public_key, preshared_key: p.preshared_key,
			endpoint_host: p.endpoint_host, endpoint_port: p.endpoint_port, allowed_ips: p.allowed_ips,
			persistent_keepalive: p.persistent_keepalive ?? KEEPALIVE, route_allowed_ips: '0',
		});
	}

	b.ensure('network', 'route', `${id}_route`, { interface: id, target: '0.0.0.0/0', table: table_of(id) });
}

/** Sections Orbo derives from a client's devices (per-device rules), by config. */
function derived_names(cfg, id) {
	const out = { network: [], firewall: [] };

	for (let c in ['network', 'firewall'])
		for (let n, s in cfg?.[c] ?? {})
			if (s?.['.type'] == 'rule' && match(n, regexp(`^${id}_[stk][0-9a-f]{12}$`)))
				push(out[c], n);

	return out;
}

/** Desired per-device sections of client `id` → set/add ops; stale ones are removed. */
function device_ops(b, cfg, id, name, enabled, devices, before) {
	const want = { network: {}, firewall: {} };

	if (enabled)
		for (let d in devices) {
			const m = mac_id(d.mac);

			want.network[`${id}_s${m}`] = { src: `${d.ip}/32`, lookup: 'main', suppress_prefixlength: '0', priority: PRIO_SUPPRESS };
			want.network[`${id}_t${m}`] = { src: `${d.ip}/32`, lookup: table_of(id), priority: PRIO_LOOKUP };
			want.firewall[`${id}_k${m}`] = {
				name: `Orbo VPN ${d.kill_switch ? 'kill switch' : 'no IPv6 bypass'}: ${name}`,
				src: '*', src_mac: d.mac, dest: 'wan', target: 'REJECT', family: d.kill_switch ? '' : 'ipv6',
			};
		}

	const have = derived_names(cfg, id);

	for (let c in ['network', 'firewall']) {
		for (let n in have[c])
			if (want[c][n] == null)
				b.remove(c, n);

		for (let n, v in want[c])
			b.ensure(c, 'rule', n, v);
	}

	// Static leases: pin the new devices' addresses, drop the pins of devices that left.
	const keep = {};

	for (let d in devices) {
		keep[mac_id(d.mac)] = true;

		if (host_of(cfg, d.mac) == null)
			b.ensure('dhcp', 'host', `orbo_pin_${mac_id(d.mac)}`, { mac: d.mac, ip: d.ip });
	}

	for (let d in before)
		if (!keep[mac_id(d.mac)])
			b.remove('dhcp', `orbo_pin_${mac_id(d.mac)}`);
}

/** Zone `vpnc` over every client interface (removed with the last client). */
function zone_ops(b, ids) {
	if (length(ids)) {
		b.ensure('firewall', 'zone', 'orbo_vpnc', {
			name: 'vpnc', network: ids, input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1',
		});
		b.ensure('firewall', 'forwarding', 'orbo_vpnc_lan', { src: 'lan', dest: 'vpnc' });
	}
	else {
		b.remove('firewall', 'orbo_vpnc');
		b.remove('firewall', 'orbo_vpnc_lan');
	}
}

function device_list(devices) {
	return map(devices, (d) => `${d.mac},${d.ip},${d.kill_switch ? 1 : 0}`);
}

/** importClient: { id, ops } (parsed is parse_wgquick's result). */
function client_import_ops(cfg, name, parsed, enabled) {
	const b = U.builder(cfg);
	const id = free_client_id(cfg);

	import_ops(b, id, trim(name), parsed, enabled);
	b.ensure('orbo', 'vpn_client', id, { name: trim(name) });
	zone_ops(b, [...client_ids(cfg), id]);

	return { id, ops: b.ops() };
}

/** updateClient: args { id, name?, enabled?, devices? (resolved) }. */
function client_update_ops(cfg, args, devices) {
	const b = U.builder(cfg);
	const id = args.id;
	const c = filter(clients_of(cfg), (x) => x.id == id)[0];
	const name = args.name != null ? trim(args.name) : c.name;
	const enabled = args.enabled ?? c.enabled;
	const list_ = devices ?? c.devices;

	b.set('network', id, { disabled: enabled ? '' : '1' });

	if (args.name != null) {
		b.set('orbo', id, { name });

		for (let p in U.sections(cfg, 'network', `wireguard_${id}`))
			b.set('network', p['.name'], { description: name });
	}

	if (devices != null)
		b.set('orbo', id, { device: device_list(devices) });

	device_ops(b, cfg, id, name, enabled, list_, c.devices);

	return b.ops();
}

function client_remove_ops(cfg, id) {
	const b = U.builder(cfg);
	const c = filter(clients_of(cfg), (x) => x.id == id)[0];

	device_ops(b, cfg, id, c.name, false, [], c.devices);

	for (let p in U.sections(cfg, 'network', `wireguard_${id}`))
		b.remove('network', p['.name']);

	b.remove('network', `${id}_route`);
	b.remove('network', id);
	b.remove('orbo', id);
	zone_ops(b, filter(client_ids(cfg), (x) => x != id));

	return b.ops();
}

/** updateClient / removeClient arguments → null or fields. */
function validate_client(cfg, args, updating) {
	const f = {};

	if (type(args?.id) != 'string' || !(args.id in client_ids(cfg)))
		f.id = 'not-found';

	if (updating) {
		if (args?.name != null && !is_label(args.name))
			f.name = 'bad-value';

		if (args?.enabled != null && type(args.enabled) != 'bool')
			f.enabled = 'bad-value';
	}

	return length(f) ? f : null;
}

export {
	SERVER,
	LABEL_SERVER,
	LABEL_CLIENT,
	DEFAULT_PORT,
	CONNECTED_AGE,
	is_key,
	is_host,
	is_label,
	server_of,
	peers_of,
	validate_server,
	server_ops,
	free_address,
	validate_peer,
	add_peer_ops,
	update_peer_ops,
	renew_peer_ops,
	remove_peer_ops,
	peer_config,
	lan_subnets,
	dump_parse,
	peer_info,
	parse_wgquick,
	clients_of,
	client_info,
	free_client_id,
	resolve_devices,
	client_import_ops,
	client_update_ops,
	client_remove_ops,
	validate_client
};
