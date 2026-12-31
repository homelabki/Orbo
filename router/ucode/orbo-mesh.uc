// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.mesh` (#250, docs/api.md): fast roaming (802.11r/k/v) and mesh
// (802.11s) satellites.
//
//   status        the installed wpad and its features, per radio whether the driver can mesh, the role
//                 (main / satellite / ap / off) with the backhaul and the pairing code; on a satellite or
//                 an access point (#345), the address the upstream router leased and its gateway
//   setHost       this router hosts the backhaul for satellites (on/off), staged through `orbo.apply stage`
//   setSatellite  this router becomes a satellite of another one (on/off), staged the same way; off
//                 also ends access point mode (#345, turned on by the setup wizard)
//
// Pure logic and the op generators in router/lib/orbo/mesh.uc (shared with orbo.wizard stage). Reads
// apk's database, `hostapd -v11r` and `wpa_supplicant -vmesh` (OpenWrt's build-feature probes),
// nl80211 (else `iw phy <phy> info`). `uci` and `orbo.apply` are rpcd's own objects: called deferred.

'use strict';

import { readfile, popen, access, lsdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as M from 'orbo.mesh';
import * as U from 'orbo.uciops';
import { board_ports, port_ops } from 'orbo.ports';
import { roles_of as switch_roles } from 'orbo.switchmode';
import * as TV from 'orbo.tv';
import { is_bridge } from 'orbo.wan';
import { listen_ports } from 'orbo.safeapply';
import * as R from 'orbo.rpc';

const ROOT = getenv('ORBO_ROOT') ?? '';
const APK_DB = `${ROOT}/lib/apk/db/installed`;
const BOARD = getenv('ORBO_BOARD_JSON') ?? '/etc/board.json';

const respond = R.respond, fail = R.fail, guard = R.attempt('orbo.mesh');
const C = R.caller(connect, 30, guard);
const bus = C.bus, acall = C.acall;

/** A method: an object returned is the answer, else rpcd waits for respond(). */
function handler(fn) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };
		let r = null;

		guard(ctx, () => { r = fn(ctx, req.args ?? {}); });

		if (type(r) == 'object')
			return r;

		return ctx.done ? null : req.defer();
	};
}

const CONFIGS = ['network', 'dhcp', 'firewall', 'wireless', 'orbo', 'system', 'mwan3'];

/* ── request plumbing ────────────────────────────────────────────────── */

/** `uci get` of several configs for the caller's session (committed + staged): done({ config: values }). */
function session_configs(ctx, names, done, i, out) {
	i ??= 0;
	out ??= {};

	if (i >= length(names))
		return done(out);

	acall(ctx, 'uci', 'get', { config: names[i], ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', `uci get ${names[i]} denied`);

		out[names[i]] = rc == UBUS_STATUS_OK ? (data?.values ?? {}) : null;
		session_configs(ctx, names, done, i + 1, out);
	});
}

/** Stages `ops` (nothing when empty: then `orbo.apply status`) and replies { status, ...extra }. */
function stage(ctx, ops, label, extra) {
	const method = length(ops) ? 'stage' : 'status';
	const a = length(ops) ? { ops, label } : {};

	acall(ctx, 'orbo.apply', method, { ...a, ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_OK)
			return respond(ctx, { status: data, ...(extra ?? {}) });

		if (data?.error)
			return respond(ctx, data, rc);

		fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
	});
}

/* ── facts ───────────────────────────────────────────────────────────── */

/** Exit status of a probe (`<bin> -v<feature>`): true (0), false (1), null without the binary. */
function probe(bin, feature) {
	if (!access(`${ROOT}${bin}`))
		return null;

	const p = popen(`${bin} -v${feature} >/dev/null 2>&1`, 'r');

	if (!p)
		return null;

	p.read('all');

	const rc = p.close();

	return rc == 0 ? true : rc == 1 ? false : null;
}

function wpad() {
	const w = M.wpad_of(M.installed_names(readfile(APK_DB)));
	const f = M.features_of(w, { ft: probe('/usr/sbin/hostapd', '11r'), mesh: probe('/usr/sbin/wpa_supplicant', 'mesh') });
	const out = { ...f };

	if (w) {
		out.package = w.package;
		out.variant = w.variant;
	}

	return out;
}

/** The wiphy of a `wifi-device` section (as orbo-wizard.uc phy_of: `phy`, else under /sys/devices/<path>). */
function phy_of(s) {
	if (type(s?.phy) == 'string')
		return s.phy;

	const m = type(s?.path) == 'string' ? match(s.path, /^([^+]+)(\+([0-9]+))?$/) : null;

	if (!m || index(m[1], '..') >= 0)
		return null;

	return sort(lsdir(`${ROOT}/sys/devices/${m[1]}/ieee80211`) ?? [])[+(m[3] ?? 0)];
}

/** mesh networks (#367): netifd's VXLAN protocol is installed (package `vxlan`). */
function vxlan() {
	return !!access(`${ROOT}/lib/netifd/proto/vxlan.sh`);
}

/** Radios (`wifi-device` sections) with what the driver says about mesh: [{ radio, band, mesh?, mesh_ap? }]. */
function radios(wireless) {
	let wiphys = null;

	try {
		const nl = require('nl80211');

		wiphys = nl.request(nl.const.NL80211_CMD_GET_WIPHY, nl.const.NLM_F_DUMP, { split_wiphy_dump: true });
	}
	catch (e) {
		wiphys = null;
	}

	const out = [];

	for (let name in sort(keys(wireless ?? {}))) {
		const s = wireless[name];

		if (s?.['.type'] != 'wifi-device')
			continue;

		const r = { radio: name };

		if (type(s.band) == 'string')
			r.band = s.band;

		const phy = phy_of(s);
		let caps = null;

		if (type(phy) == 'string' && match(phy, /^[A-Za-z0-9_.-]+$/)) {
			caps = M.mesh_of_wiphy(filter(type(wiphys) == 'array' ? wiphys : [], (w) => w?.wiphy_name == phy));

			if (caps == null) {
				const p = popen(`iw phy ${phy} info 2>/dev/null`, 'r');

				if (p) {
					caps = M.mesh_of_iw(p.read('all'));
					p.close();
				}
			}
		}

		if (caps) {
			r.mesh = caps.mesh;
			r.mesh_ap = caps.mesh_ap;
		}

		push(out, r);
	}

	return out;
}

/** `n` random bytes as lowercase hex (the mesh id and key of a new backhaul). */
function random_hex(n) {
	const raw = substr(readfile('/dev/urandom', n) ?? '', 0, n);
	let out = '';

	for (let i = 0; i < length(raw); i++)
		out += sprintf('%02x', ord(raw, i));

	return length(out) == 2 * n ? out : substr(sprintf('%08x%08x%08x%08x', time(), clock()?.[1] ?? 0, n * 7919, time() * 31), 0, 2 * n);
}

function read_board() {
	try {
		return json(readfile(BOARD) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function ui_port() {
	const c = cursor();
	const out = [...listen_ports(c.get('uhttpd', 'orbo', 'listen_http')), ...listen_ports(c.get('uhttpd', 'orbo', 'listen_https'))];

	return length(out) ? out[0] : 8888;
}

function hostname_of(cfg) {
	return U.opt(U.sections(cfg, 'system', 'system')[0], 'hostname') ?? 'OpenWrt';
}

/**
 * Satellite and access point (#345): the LAN address the upstream router leased (`network.satellite`)
 * and its gateway, { address?, gateway? } (empty while there is no lease).
 */
function upstream() {
	let st = null;

	try {
		st = bus().call('network.interface.satellite', 'status', {});
	}
	catch (e) {
		st = null;
	}

	const out = {};
	const a = st?.['ipv4-address']?.[0]?.address;

	if (type(a) == 'string')
		out.address = a;

	for (let r in st?.route ?? [])
		if (r?.target == '0.0.0.0' && r?.mask == 0 && type(r?.nexthop) == 'string')
			out.gateway ??= r.nexthop;

	return out;
}

/* ── methods ─────────────────────────────────────────────────────────── */

/** The role part of `status` from a config (committed). */
function role_view(cfg) {
	const role = M.role_of(cfg);
	const st = cfg?.orbo?.[M.STATE];
	const out = { role };

	if (role == 'main') {
		const m = cfg?.wireless?.[M.MESH_IFACE];
		const radio = U.opt(m, 'device');
		const rs = cfg?.wireless?.[radio];
		const pair = M.pair_of(cfg);

		out.host = {
			radio,
			band: U.opt(rs, 'band'),
			channel: +(U.opt(rs, 'channel') ?? 0),
			width: M.width_of(U.opt(rs, 'htmode')),
			mesh_id: U.opt(m, 'mesh_id'),
		};

		if (pair && length(pair.s) && length(pair.p) >= 8)
			out.host.code = M.encode_code(pair);
	}
	else if (role == 'satellite') {
		const pair = M.decode_code(U.opt(st, 'code'));

		out.satellite = { backhaul: U.opt(st, 'backhaul') == 'wired' ? 'wired' : 'wireless' };

		if (pair?.h)
			out.satellite.main = pair.h;

		if (pair?.s)
			out.satellite.ssid = pair.s;

		if (U.opt(st, 'radio'))
			out.satellite.radio = U.opt(st, 'radio');
	}

	return out;
}

/** The backhaul's interface name from netifd (`wireless.orbo_mesh` → e.g. `phy1-mesh0`), or null. */
function mesh_ifname() {
	let st = null;

	try {
		st = bus().call('network.wireless', 'status', {});
	}
	catch (e) {
		st = null;
	}

	for (let name, r in (type(st) == 'object' ? st : {}))
		for (let i in r?.interfaces ?? [])
			if (i?.section == M.MESH_IFACE && type(i?.ifname) == 'string' && match(i.ifname, /^[A-Za-z0-9_.-]{1,15}$/))
				return i.ifname;

	return null;
}

function command_out(cmd) {
	const p = popen(`${cmd} 2>/dev/null`, 'r');

	if (!p)
		return null;

	const out = p.read('all');

	return p.close() == 0 ? out : null;
}

/** Mesh peers (the map, #250): [] while the backhaul is not up. */
function peers() {
	const ifname = mesh_ifname();

	if (!ifname)
		return [];

	return M.peers_of(M.parse_stations(command_out(`iw dev ${ifname} station dump`)), M.parse_mpaths(command_out(`iw dev ${ifname} mpath dump`)));
}

function iface_up(name) {
	try {
		return bus().call(`network.interface.${name}`, 'status', {})?.up === true;
	}
	catch (e) {
		return false;
	}
}

function m_status() {
	const c = cursor();
	const cfg = {};

	for (let n in CONFIGS)
		cfg[n] = c.get_all(n) ?? {};

	const out = { wpad: wpad(), radios: radios(cfg.wireless), package: M.MESH_PACKAGE, ...role_view(cfg) };

	if (type(cfg.wireless?.[M.MESH_IFACE]) == 'object')
		out.peers = peers();

	if (M.is_client(cfg))
		out.upstream = upstream();

	// Guest and Smart home over the mesh link (#367)
	if (out.role == 'main') {
		out.vxlan = vxlan();
		out.side_nets = M.vx_able(cfg);
	}

	const vx = M.vx_nets(cfg);

	if (length(vx))
		out.side = map(vx, (n) => ({ network: n, up: iface_up(M.vx_of(n)) }));

	return out;
}

function m_set_host(ctx, args) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	session_configs(ctx, CONFIGS, (cfg) => {
		const w = wpad();
		const bad = M.host_errors(cfg, args, { wpad: w, radios: radios(cfg.wireless), vxlan: vxlan() });

		if (bad)
			return fail(ctx, 'invalid', 'mesh cannot be changed, nothing was staged', bad);

		const b = U.builder(cfg);

		M.host_ops(b, args.enabled, { radio: args.radio, mesh_id: `orbo-${random_hex(4)}`, key: random_hex(16), wnm: w.wnm, side: args.side });
		stage(ctx, b.ops(), M.LABEL[args.enabled ? 'host_on' : 'host_off']);
	});
}

function m_set_satellite(ctx, args) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	session_configs(ctx, CONFIGS, (cfg) => {
		const w = wpad();
		const bad = M.satellite_errors(cfg, args, { wpad: w, radios: radios(cfg.wireless), bridge: is_bridge(cfg), vxlan: vxlan() });

		if (bad)
			return fail(ctx, 'invalid', 'satellite mode cannot be changed, nothing was staged', bad);

		const on = args.enabled;
		const pair = on ? M.decode_code(args.code) : null;
		const b = U.builder(cfg);

		// Every Ethernet port joins the LAN bridge: a cable from the main router works in any of them.
		if (on) {
			const ports = board_ports(read_board());
			const roles = {};

			for (let p in ports)
				roles[p.device] = 'lan';

			// Guest and Smart home of the code (#353, #367) need their network, pool and zone here.
			const used = {};

			for (let n in M.pair_side(pair, args.backhaul))
				used[n] = true;

			if (length(ports))
				port_ops(b, ports, roles, used);

			TV.sync(b);	// TV box port (#425): gone with the uplinks
		}

		const fallback = on ? M.fallback_of(pair) : null;

		// Leaving switch mode (#401): its Guest and Smart home ports get a routed network again.
		const was = !on && M.role_of(cfg) == 'switch' ? switch_roles(board_ports(read_board()), cfg.network) : null;

		M.satellite_ops(b, on, { pair, backhaul: args.backhaul, wnm: w.wnm, fallback, roles: was });

		const st = cfg?.orbo?.[M.STATE];
		const routed = U.parse_cidr(U.opt(st, 'lan_ipaddr')) ?? U.iface_cidr(cfg?.network?.lan);
		const extra = {
			hostname: hostname_of(cfg),
			port: ui_port(),
			fallback: on ? fallback.address : (routed?.address ?? '192.168.1.1'),
		};

		if (on && pair.h)
			extra.main = pair.h;

		stage(ctx, b.ops(), M.LABEL[on ? 'sat_on' : 'sat_off'], extra);
	});
}

return {
	'orbo.mesh': {
		status: { args: {}, call: handler(m_status) },
		setHost: { args: { enabled: false, radio: '', side: false }, call: handler(m_set_host) },
		setSatellite: { args: { enabled: false, code: '', backhaul: '' }, call: handler(m_set_satellite) },
	},
};
