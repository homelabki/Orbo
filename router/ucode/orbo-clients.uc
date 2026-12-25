// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.clients`, the client inventory (#40, docs/api.md).
//
// One list from what the router already knows: DHCP leases and host hints (luci-rpc), the ARP
// table (/proc/net/arp), the bridge forwarding database (/sys/class/net/<bridge>/brforward, which
// port a MAC is on and whether it is still there), Wi-Fi associations (iwinfo assoclist on every
// AP interface), static leases, blocking rules and speed
// limits (UCI), names and first-seen dates (/etc/orbo/clients.json) and the offline vendor table
// (orbo/oui.uc). nlbwmon is not needed. Access points (#346): other Orbo devices from umdns's cache
// (`umdns browse`, their `_http._tcp` announcement with TXT app=orbo and role=…) and, on a mesh main
// router, the backhaul's peers (`orbo.mesh status`); the user's mark lives in clients.json.
//
// Fixed IPs, blocking and speed limits change dhcp/firewall config, so they are staged through
// `orbo.apply stage` with the caller's session (safe apply: review, apply with rollback, keep).
// Names live in /etc/orbo/clients.json and take effect at once: they change nothing on the network.
//
// `luci-rpc`, `iwinfo` and `orbo.apply` are served by rpcd itself, the process running this
// script, so they are called asynchronously (conn.defer); netifd and the files are read
// synchronously. No shell, no daemon.

'use strict';

import { readfile, open, rename, mkdir, access, lsdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as C from 'orbo.clients';
import OUI from 'orbo.oui';
import * as R from 'orbo.rpc';
import * as A from 'orbo.approval'; // device approval (#358)

const META_DIR = getenv('ORBO_CLIENTS_DIR') ?? '/etc/orbo';
const META_FILE = `${META_DIR}/clients.json`;
const META_MAX = 1000;
const MAX_LABEL = 120;
const WOL_PORT = 9;

const respond = R.respond, fail = R.fail, need_session = R.need_session;
const guard = R.attempt('orbo.clients'), handler = R.deferred('orbo.clients');

let conn = null;
let oui = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

function vendor(mac) {
	oui ??= C.oui_decode(OUI);
	return C.vendor(oui, mac);
}

/* ── request plumbing ────────────────────────────────────────────────── */

/** Asynchronous call to an object served by rpcd; cb(rc, data) runs exactly once. */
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
		// A missing object (no luci-rpc, no iwinfo) is not a broken connection: keep it, other
		// deferred calls may be in flight on it.
		const e = conn?.error?.();

		if (e && !match(e, /not found/i))
			conn = null;

		once(UBUS_STATUS_NOT_FOUND, null);
	}
}

/** Runs [object, method, args] calls at once; done(results) gets each reply, or null when it failed. */
function parallel(ctx, calls, done) {
	const out = [];
	let left = length(calls);

	if (!left)
		return done(out);

	const one = (i) => acall(ctx, calls[i][0], calls[i][1], calls[i][2], (rc, data) => {
		out[i] = rc == UBUS_STATUS_OK ? data : null;

		if (--left == 0)
			done(out);
	});

	for (let i = 0; i < length(calls); i++)
		one(i);
}

function call_or_null(object, method, args) {
	try {
		return bus().call(object, method, args ?? {});
	}
	catch (e) {
		return null;
	}
}

/* ── names and first-seen dates ──────────────────────────────────────── */

function load_meta() {
	let m = null;

	try {
		m = json(readfile(META_FILE) ?? 'null');
	}
	catch (e) {
		m = null;
	}

	return type(m) == 'object' ? m : {};
}

function write_atomic(path, content, mode) {
	const tmp = `${path}.tmp`;
	const f = open(tmp, 'w', mode);

	if (!f)
		return false;

	f.write(content);
	f.close();

	return rename(tmp, path);
}

function save_meta(m) {
	mkdir(META_DIR, 0700);
	return write_atomic(META_FILE, sprintf('%J', m), 0600);
}

/* ── what the router knows ───────────────────────────────────────────── */

/** Bridges with their forwarding database and port names: { br: { fdb, ports } }. */
function bridges(devices) {
	const out = {};

	for (let name, d in devices ?? {}) {
		if (d?.type != 'bridge')
			continue;

		const ports = {};

		for (let m in lsdir(`/sys/class/net/${name}/brif`) ?? d['bridge-members'] ?? []) {
			const n = hex(trim(readfile(`/sys/class/net/${name}/brif/${m}/port_no`) ?? ''));

			if (n == n)
				ports[n] = m;
		}

		out[name] = { fdb: C.parse_fdb(readfile(`/sys/class/net/${name}/brforward`)), ports };
	}

	return out;
}

/**
 * Collects every source and merges them; done(view) gets { clients, src, uci: { dhcp, firewall } }.
 */
function inventory(ctx, done) {
	const c = cursor();
	const dhcp = c.get_all('dhcp') ?? {};
	const firewall = c.get_all('firewall') ?? {};
	const dump = call_or_null('network.interface', 'dump');
	const wireless = call_or_null('network.wireless', 'status');
	const devices = call_or_null('network.device', 'status');
	const radios = C.radios(wireless);
	const own = {};

	for (let name, d in devices ?? {}) {
		const m = C.norm_mac(d?.macaddr);

		if (m)
			own[m] = true;
	}

	const aps = filter(keys(radios), (i) => radios[i].mode == 'ap');
	// access points (#346): mesh peers only on a mesh main router.
	const mesh_main = c.get('orbo', 'mesh', 'role') == 'main';
	const calls = [
		['luci-rpc', 'getDHCPLeases', {}],
		['luci-rpc', 'getHostHints', {}],
		['umdns', 'browse', { array: true }],
		...(mesh_main ? [['orbo.mesh', 'status', {}]] : []),
		...map(aps, (i) => ['iwinfo', 'assoclist', { device: i }]),
	];
	const first = mesh_main ? 4 : 3;

	parallel(ctx, calls, (r) => {
		const leases = r[0]?.dhcp_leases ?? map(C.parse_leases(readfile('/tmp/dhcp.leases')), (l) => ({
			expires: l.expires ? max(0, l.expires - time()) : false, macaddr: l.mac, ipaddr: l.ip, hostname: l.hostname,
		}));
		const stations = [];

		for (let i = 0; i < length(aps); i++)
			for (let s in r[first + i]?.results ?? [])
				push(stations, { ...s, ifname: aps[i] });

		const meta = load_meta();
		const hosts = C.static_hosts(dhcp);
		const mesh_peers = {};

		for (let p in (mesh_main ? r[3]?.peers : null) ?? []) {
			const m = C.norm_mac(p?.mac);

			if (m)
				mesh_peers[m] = true;
		}

		const nets = C.client_networks(dump, C.relayed_networks(c.get_all('network')));
		const src = {
			now: time(),
			leases,
			leases6: r[0]?.dhcp6_leases ?? [],
			hints: r[1] ?? {},
			arp: C.parse_arp(readfile('/proc/net/arp')),
			fdb: bridges(devices),
			stations,
			radios,
			nets,
			own,
			hosts,
			blocks: C.block_rules(firewall),
			limits: C.limit_includes(firewall),
			meta,
			vendor,
			orbo: C.orbo_hosts(r[2]),
			mesh_peers,
		};
		const clients = C.merge(src);
		const m2 = C.update_meta(meta, clients, src.now, META_MAX);

		if (m2) {
			save_meta(m2);

			for (let cl in clients)
				cl.first_seen ??= m2[cl.mac]?.first_seen;
		}

		// device approval (#358): on a home network, not approved yet, so kept off the Internet.
		const approval = A.parse_state(readfile(A.STATE));

		if (approval?.active)
			for (let cl in clients)
				if ((cl.network == null || cl.network in (approval.networks ?? [])) && A.waiting(approval, cl.mac))
					cl.waiting = true;

		done({ clients, src, dhcp, firewall });
	});
}

function find(view, mac) {
	for (let c in view.clients)
		if (c.mac == mac)
			return c;

	return null;
}

/* ── argument checks ─────────────────────────────────────────────────── */

function need_mac(ctx, args) {
	const mac = C.norm_mac(args.mac);

	if (!mac)
		fail(ctx, 'invalid', 'mac must be a MAC address', { mac: args.mac == null ? 'required' : 'bad-value' });

	return mac;
}

function label_of(args, fallback) {
	const l = args.label;

	return (type(l) == 'string' && length(l) && length(l) <= MAX_LABEL) ? l : substr(fallback, 0, MAX_LABEL);
}

/** Stages a change set through orbo.apply with the caller's session; replies with its answer. */
function stage(ctx, plan, args) {
	if (plan.fields)
		return fail(ctx, 'invalid', 'invalid request', plan.fields);

	acall(ctx, 'orbo.apply', 'stage', { ops: plan.ops, label: label_of(args, plan.label), ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_NOT_FOUND && data == null)
			return fail(ctx, 'unknown', 'orbo.apply is not available');

		respond(ctx, data ?? {}, rc);
	});
}

/** Mutating methods: session, MAC, then the inventory. */
function changer(fn) {
	return handler((ctx, args) => {
		if (!need_session(ctx))
			return;

		const mac = need_mac(ctx, args);

		if (!mac)
			return;

		inventory(ctx, (view) => fn(ctx, args, mac, view));
	});
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_list(ctx) {
	inventory(ctx, (view) => respond(ctx, { clients: view.clients }));
}

function m_get(ctx, args) {
	const mac = need_mac(ctx, args);

	if (!mac)
		return;

	inventory(ctx, (view) => {
		const c = find(view, mac);

		if (!c)
			return fail(ctx, 'not-found', `client ${mac} not found`);

		const hosts = filter(view.src.hosts, (h) => mac in h.macs);
		const sections = {};

		if (length(hosts))
			sections.host = hosts[0].section;

		if (length(view.src.blocks[mac] ?? []))
			sections.block = map(view.src.blocks[mac], (b) => b.section);

		if (view.src.limits[C.mac12(mac)])
			sections.limit = view.src.limits[C.mac12(mac)].section;

		respond(ctx, { ...c, sections });
	});
}

function m_rename(ctx, args) {
	const mac = need_mac(ctx, args);

	if (!mac)
		return;

	const bad = C.check_name(args.name);

	if (bad)
		return fail(ctx, 'invalid', 'invalid name', { name: bad });

	const name = trim(args.name ?? '');
	const meta = load_meta();

	if (length(name))
		meta[mac] = { ...(meta[mac] ?? {}), name };
	else if (meta[mac]) {
		delete meta[mac].name;
	}

	if (!save_meta(meta))
		return fail(ctx, 'unknown', `cannot write ${META_FILE}`);

	inventory(ctx, (view) => {
		const c = find(view, mac);

		c ? respond(ctx, c) : fail(ctx, 'not-found', `client ${mac} not found`);
	});
}

/** access points (#346): the user's mark, true or false; no `ap` = automatic again. Kept in clients.json. */
function m_set_access_point(ctx, args) {
	const mac = need_mac(ctx, args);

	if (!mac)
		return;

	if (args.ap != null && type(args.ap) != 'bool')
		return fail(ctx, 'invalid', 'ap must be true or false', { ap: 'bad-value' });

	const meta = load_meta();

	if (args.ap != null)
		meta[mac] = { ...(meta[mac] ?? {}), ap: args.ap };
	else if (meta[mac])
		delete meta[mac].ap;

	if (!save_meta(meta))
		return fail(ctx, 'unknown', `cannot write ${META_FILE}`);

	inventory(ctx, (view) => {
		const c = find(view, mac);

		c ? respond(ctx, c) : fail(ctx, 'not-found', `client ${mac} not found`);
	});
}

const m_set_fixed_ip = changer((ctx, args, mac, view) => {
	stage(ctx, C.fixed_ip_ops(mac, args.ip, find(view, mac), view.src.hosts, view.src.nets, view.src.leases), args);
});

const m_block = changer((ctx, args, mac, view) => {
	stage(ctx, C.block_ops(mac, find(view, mac), view.firewall, view.src.blocks), args);
});

const m_unblock = changer((ctx, args, mac, view) => {
	stage(ctx, C.unblock_ops(mac, find(view, mac), view.firewall, view.src.blocks), args);
});

const m_set_limits = changer((ctx, args, mac, view) => {
	const plan = C.limit_ops(mac, args.down, args.up, find(view, mac), view.src.limits);

	if (plan.file && !access(plan.file.path)) {
		mkdir(META_DIR, 0700);
		mkdir(C.LIMIT_DIR, 0755);

		if (!write_atomic(plan.file.path, plan.file.content, 0644))
			return fail(ctx, 'unknown', `cannot write ${plan.file.path}`);
	}

	stage(ctx, plan, args);
});

function m_wake(ctx, args) {
	const mac = need_mac(ctx, args);

	if (!mac)
		return;

	inventory(ctx, (view) => {
		const c = find(view, mac);
		const nets = view.src.nets;
		const net = (c?.ipv4 ? C.network_of(nets, c.ipv4) : null) ??
			filter(nets, (n) => n.name == (c?.network ?? 'lan'))[0] ?? nets[0];

		if (!net)
			return fail(ctx, 'invalid', 'no network to send the packet on', { mac: 'no-network' });

		const address = C.broadcast(net.address, net.mask);
		let socket = null;

		try {
			socket = require('socket');
		}
		catch (e) {
			return fail(ctx, 'unknown', 'ucode-mod-socket is not installed');
		}

		const s = socket.create(socket.AF_INET, socket.SOCK_DGRAM);

		if (!s)
			return fail(ctx, 'unknown', `socket: ${socket.error()}`);

		s.setopt(socket.SOL_SOCKET, socket.SO_BROADCAST, true);

		const n = s.send(C.magic_packet(mac), 0, { family: socket.AF_INET, address, port: WOL_PORT });

		s.close();

		if (n != 102)
			return fail(ctx, 'unknown', `send to ${address}: ${socket.error()}`);

		respond(ctx, { sent: true, mac, network: net.name, address, port: WOL_PORT });
	});
}

return {
	'orbo.clients': {
		list: { args: {}, call: handler(m_list) },
		get: { args: { mac: '' }, call: handler(m_get) },
		rename: { args: { mac: '', name: '' }, call: handler(m_rename) },
		setFixedIp: { args: { mac: '', ip: '', label: '' }, call: m_set_fixed_ip },
		block: { args: { mac: '', label: '' }, call: m_block },
		unblock: { args: { mac: '', label: '' }, call: m_unblock },
		setLimits: { args: { mac: '', down: 0, up: 0, label: '' }, call: m_set_limits },
		wake: { args: { mac: '' }, call: handler(m_wake) },
		setAccessPoint: { args: { mac: '', ap: true }, call: handler(m_set_access_point) },
	},
};
