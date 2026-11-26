// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.vpn`, WireGuard server, peers and VPN clients with policy
// routing (docs/api.md › orbo.vpn, #54). The UCI mapping lives in the pure module orbo.vpn
// (router/lib/orbo/vpn.uc); every write is staged through `orbo.apply stage`, so it goes through
// safe apply (apply with rollback → keep) like any other change.
//
// Keys are made on the router with `wg genkey` / `wg pubkey` (one short process each; the private
// key goes to `wg pubkey` on stdin, never on a command line or to disk). No method returns a
// private key, except `addPeer`, whose reply carries the new device's config once: Orbo keeps only
// that peer's public key.
//
// rpcd serves `uci` and `orbo.apply` from this same process, so both are called asynchronously
// (conn.defer); netifd's `network.interface dump` is another daemon and is called synchronously.

'use strict';

import { readfile, popen, unlink, mkdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as V from 'orbo.vpn';

const STATE_DIR = getenv('ORBO_STATE_DIR') ?? '/var/run/orbo';
const CONFIGS = ['network', 'firewall', 'dhcp', 'orbo'];

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'timeout': UBUS_STATUS_TIMEOUT,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

/** One write at a time: peer addresses and client ids are allocated from the staged view. */
let busy = false;

/** Public key of the last private key seen (status is polled; one `wg pubkey` per key). */
let pub_cache = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (as in orbo-ports.uc) ──────────────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	if (ctx.owns_busy)
		busy = false;

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout).
	}
}

function fail(ctx, kind, message, fields) {
	const error = { kind, message };

	if (fields && length(fields))
		error.fields = fields;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		warn(`orbo.vpn: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
		fail(ctx, 'unknown', `${e}`);
	}
}

/** Asynchronous call to an rpcd object; cb(rc, data) runs exactly once. */
function acall(ctx, object, method, args, cb) {
	let called = false;

	const once = (rc, data) => {
		if (called)
			return;

		called = true;
		guard(ctx, () => cb(rc, data));
	};

	let d = null;

	try {
		d = bus().defer(object, method, args, once);
	}
	catch (e) {
		d = null;
	}

	if (!d && !called) {
		conn = null;
		once(UBUS_STATUS_CONNECTION_FAILED, null);
	}
}

/** `uci get` of the configs for the caller's session (committed + staged): done({ config: values }). */
function configs(ctx, done, i, out) {
	i ??= 0;
	out ??= {};

	if (i >= length(CONFIGS))
		return done(out);

	const args = { config: CONFIGS[i] };

	if (ctx.sid)
		args.ubus_rpc_session = ctx.sid;

	acall(ctx, 'uci', 'get', args, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', `uci get ${CONFIGS[i]} denied`);

		out[CONFIGS[i]] = rc == UBUS_STATUS_OK ? (data?.values ?? {}) : {};
		configs(ctx, done, i + 1, out);
	});
}

function handler(fn, writes) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		guard(ctx, () => {
			if (writes) {
				if (!ctx.sid)
					return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

				if (busy)
					return fail(ctx, 'conflict', 'another VPN change is being staged');

				busy = true;
				ctx.owns_busy = true;
			}

			fn(ctx, req.args ?? {});
		});

		return ctx.done ? null : req.defer();
	};
}

/** Stages ops through orbo.apply; then(status) on success, else its error is passed on. */
function stage(ctx, ops, label, then) {
	const method = length(ops) ? 'stage' : 'status';
	const args = length(ops) ? { ops, label, ubus_rpc_session: ctx.sid } : { ubus_rpc_session: ctx.sid };

	acall(ctx, 'orbo.apply', method, args, (rc, data) => {
		if (rc == UBUS_STATUS_OK)
			return then(data);

		if (data?.error)
			return respond(ctx, data, rc);

		fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
	});
}

/* ── keys and live state (short processes, synchronous) ───────────────── */

function genkey() {
	const p = popen('wg genkey 2>/dev/null', 'r');
	const k = trim(p?.read('all') ?? '');

	p?.close();

	return V.is_key(k) ? k : null;
}

/** Public key of `priv`: the key goes to `wg pubkey` on stdin, the public one comes back in a file. */
function pubkey(priv) {
	if (!V.is_key(priv))
		return null;

	if (pub_cache?.priv == priv)
		return pub_cache.pub;

	mkdir(STATE_DIR, 0700);

	// rpcd runs plugins in one thread: one fixed scratch file is enough.
	const out = `${STATE_DIR}/vpn-pubkey`;
	const p = popen(`wg pubkey >${out} 2>/dev/null`, 'w');

	if (!p)
		return null;

	p.write(`${priv}\n`);
	p.close();

	const k = trim(readfile(out) ?? '');

	unlink(out);

	if (!V.is_key(k))
		return null;

	pub_cache = { priv, pub: k };

	return k;
}

/** Peer lines of `wg show all dump` (the interface lines, which hold private keys, are dropped). */
function wg_dump() {
	const p = popen('wg show all dump 2>/dev/null', 'r');
	const text = p?.read('all');

	p?.close();

	return V.dump_parse(text);
}

function iface_dump() {
	try {
		return bus().call('network.interface', 'dump', {})?.interface ?? [];
	}
	catch (e) {
		return [];
	}
}

/** WAN address for peer configs without an endpoint: the first up interface with a default route. */
function wan_address(dump) {
	for (let i in dump) {
		if (!i.up || i.interface == V.SERVER)
			continue;

		for (let r in i.route ?? [])
			if (r.target == '0.0.0.0' && r.mask == 0 && length(i['ipv4-address'] ?? []))
				return i['ipv4-address'][0].address;
	}

	return null;
}

function up_of(dump) {
	const out = {};

	for (let i in dump)
		out[i.interface] = !!i.up;

	return out;
}

function leasefile() {
	let f = null;

	cursor().foreach('dhcp', 'dnsmasq', (s) => { f ??= s.leasefile; });

	return f ?? '/tmp/dhcp.leases';
}

/** MAC (lower case) → IPv4 address from the DHCP lease file. */
function leases() {
	const out = {};

	for (let line in split(readfile(leasefile()) ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) >= 3)
			out[lc(f[1])] = f[2];
	}

	return out;
}

/* ── methods ─────────────────────────────────────────────────────────── */

function status_of(cfg) {
	const now = time();
	const dump = iface_dump(), up = up_of(dump), live = wg_dump();
	const srv = V.server_of(cfg);
	let server = null;

	if (srv) {
		server = {
			interface: srv.interface, enabled: srv.enabled, up: !!up[srv.interface], port: srv.port,
			address: srv.address, subnet: srv.subnet,
		};

		if (srv.endpoint)
			server.endpoint = srv.endpoint;

		const auto = wan_address(dump);

		if (auto)
			server.wan_address = auto;

		const pub = pubkey(cfg.network[V.SERVER].private_key);

		if (pub)
			server.public_key = pub;
	}

	return {
		server,
		peers: map(V.peers_of(cfg), (p) => V.peer_info(p, live[V.SERVER], now)),
		clients: map(V.clients_of(cfg), (c) => {
			const o = V.client_info(c, live, now);

			o.up = !!up[c.id];
			return o;
		}),
	};
}

function m_status(ctx) {
	configs(ctx, (cfg) => respond(ctx, status_of(cfg)));
}

function m_set_server(ctx, args) {
	configs(ctx, (cfg) => {
		const bad = V.validate_server(cfg, args);

		if (bad)
			return fail(ctx, 'invalid', 'invalid VPN server settings, nothing was staged', bad);

		let key = null;

		if (!V.server_of(cfg)?.has_key) {
			key = genkey();

			if (!key)
				return fail(ctx, 'unknown', '`wg genkey` failed (is wireguard-tools installed?)');
		}

		stage(ctx, V.server_ops(cfg, args, key), V.LABEL_SERVER, (st) => respond(ctx, st));
	});
}

/**
 * Keys for a device config: issue(cfg, (k) => …) with { srv, server_pub, endpoint, priv, pub }, or
 * the request fails (no server key, no endpoint, `wg genkey` missing).
 */
function issue(ctx, cfg, then) {
	const srv = V.server_of(cfg);
	const server_pub = pubkey(cfg.network[V.SERVER].private_key);
	const endpoint = srv.endpoint ?? wan_address(iface_dump());

	if (!server_pub)
		return fail(ctx, 'unknown', 'cannot read the server public key (`wg pubkey` failed)');

	if (!endpoint)
		return fail(ctx, 'invalid', 'no endpoint: set one, or connect the WAN first', { endpoint: 'required' });

	const priv = genkey(), pub = pubkey(priv);

	if (!priv || !pub)
		return fail(ctx, 'unknown', '`wg genkey` failed (is wireguard-tools installed?)');

	then({ srv, server_pub, endpoint, priv, pub });
}

function m_add_peer(ctx, args) {
	configs(ctx, (cfg) => {
		const bad = V.validate_peer(cfg, args, true);

		if (bad)
			return fail(ctx, 'invalid', 'invalid VPN peer, nothing was staged', bad);

		issue(ctx, cfg, (k) => {
			const access = args.access ?? 'full';
			const r = V.add_peer_ops(cfg, { name: args.name, access }, k.pub);

			stage(ctx, r.ops, V.LABEL_SERVER, (st) => {
				const peer = { id: r.id, name: trim(args.name), address: r.address, access, enabled: true, public_key: k.pub,
					connected: false, rx_bytes: 0, tx_bytes: 0 };

				respond(ctx, { peer, config: V.peer_config(k.srv, peer, k.priv, k.server_pub, k.endpoint, V.lan_subnets(cfg)), status: st });
			});
		});
	});
}

/** A new key pair for an existing peer: its config is issued again (once), the old one stops working. */
function m_renew_peer(ctx, args) {
	configs(ctx, (cfg) => {
		if (!V.server_of(cfg))
			return fail(ctx, 'invalid', 'no VPN server', { server: 'not-found' });

		if (V.validate_peer(cfg, { id: args.id }, false))
			return fail(ctx, 'not-found', 'no such VPN peer', { id: 'not-found' });

		issue(ctx, cfg, (k) => {
			const p = filter(V.peers_of(cfg), (x) => x.id == args.id)[0];

			stage(ctx, V.renew_peer_ops(cfg, p.id, k.pub), V.LABEL_SERVER, (st) => {
				const peer = { id: p.id, name: p.name, address: p.address, access: p.access, enabled: p.enabled, public_key: k.pub,
					connected: false, rx_bytes: 0, tx_bytes: 0 };

				respond(ctx, { peer, config: V.peer_config(k.srv, peer, k.priv, k.server_pub, k.endpoint, V.lan_subnets(cfg)), status: st });
			});
		});
	});
}

function m_update_peer(ctx, args) {
	configs(ctx, (cfg) => {
		const bad = V.validate_peer(cfg, args, false);

		if (bad)
			return fail(ctx, 'invalid', 'invalid VPN peer change, nothing was staged', bad);

		stage(ctx, V.update_peer_ops(cfg, args), V.LABEL_SERVER, (st) => respond(ctx, st));
	});
}

function m_remove_peer(ctx, args) {
	configs(ctx, (cfg) => {
		if (V.validate_peer(cfg, { id: args.id }, false))
			return fail(ctx, 'not-found', 'no such VPN peer', { id: 'not-found' });

		stage(ctx, V.remove_peer_ops(cfg, args.id), V.LABEL_SERVER, (st) => respond(ctx, st));
	});
}

function m_import_client(ctx, args) {
	configs(ctx, (cfg) => {
		const f = {};

		if (!V.is_label(args.name))
			f.name = args.name == null ? 'required' : 'bad-value';

		if (args.enabled != null && type(args.enabled) != 'bool')
			f.enabled = 'bad-value';

		const parsed = V.parse_wgquick(args.config);

		for (let k, v in parsed.fields ?? {})
			f[k] = v;

		if (!length(f) && V.free_client_id(cfg) == null)
			f.config = 'too-many';

		if (length(f))
			return fail(ctx, 'invalid', 'invalid VPN client, nothing was staged', f);

		const enabled = args.enabled ?? true;
		const r = V.client_import_ops(cfg, args.name, parsed, enabled);

		stage(ctx, r.ops, V.LABEL_CLIENT, (st) => {
			const p = parsed.peers[0];

			respond(ctx, {
				client: {
					id: r.id, name: trim(args.name), enabled, up: false,
					endpoint: `${index(p.endpoint_host, ':') >= 0 ? `[${p.endpoint_host}]` : p.endpoint_host}:${p.endpoint_port}`,
					addresses: parsed.iface.addresses, devices: [], connected: false, rx_bytes: 0, tx_bytes: 0,
				},
				ignored: parsed.ignored,
				status: st,
			});
		});
	});
}

function m_update_client(ctx, args) {
	configs(ctx, (cfg) => {
		const bad = V.validate_client(cfg, args, true);

		if (bad)
			return fail(ctx, 'invalid', 'invalid VPN client change, nothing was staged', bad);

		let devices = null;

		if (args.devices != null) {
			const r = V.resolve_devices(cfg, args.id, args.devices, leases());

			if (r.fields)
				return fail(ctx, 'invalid', 'invalid VPN client devices, nothing was staged', r.fields);

			devices = r.devices;
		}

		stage(ctx, V.client_update_ops(cfg, args, devices), V.LABEL_CLIENT, (st) => respond(ctx, st));
	});
}

function m_remove_client(ctx, args) {
	configs(ctx, (cfg) => {
		if (V.validate_client(cfg, { id: args.id }, false))
			return fail(ctx, 'not-found', 'no such VPN client', { id: 'not-found' });

		stage(ctx, V.client_remove_ops(cfg, args.id), V.LABEL_CLIENT, (st) => respond(ctx, st));
	});
}

return {
	'orbo.vpn': {
		status: { args: {}, call: handler(m_status) },
		setServer: { args: { enabled: true, port: 0, subnet: '', endpoint: '' }, call: handler(m_set_server, true) },
		addPeer: { args: { name: '', access: '' }, call: handler(m_add_peer, true) },
		renewPeer: { args: { id: '' }, call: handler(m_renew_peer, true) },
		updatePeer: { args: { id: '', name: '', access: '', enabled: true }, call: handler(m_update_peer, true) },
		removePeer: { args: { id: '' }, call: handler(m_remove_peer, true) },
		importClient: { args: { name: '', config: '', enabled: true }, call: handler(m_import_client, true) },
		updateClient: { args: { id: '', name: '', enabled: true, devices: [] }, call: handler(m_update_client, true) },
		removeClient: { args: { id: '' }, call: handler(m_remove_client, true) },
	},
};
