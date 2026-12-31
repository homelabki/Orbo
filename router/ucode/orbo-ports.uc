// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.ports`, Ethernet ports and their roles (docs/api.md).
//
// The port layout comes from /etc/board.json, link state from sysfs, what is behind each port from
// the bridge FDB and the neighbour table. Roles are read from and written to `network` (plus
// `dhcp`/`firewall` for guest and IoT) by the pure module orbo.ports (router/lib/orbo/ports.uc).
// setRoles never writes UCI itself: it stages through `orbo.apply stage`, so the change goes
// through safe apply (apply with rollback → keep) like any other. Without a `wan` port (repeater
// mode, #182) it needs a Wi-Fi uplink and keeps mwan3 on the uplinks that are left (orbo.wan).
//
// rpcd serves `uci` and `orbo.apply` from this same process, so both are called asynchronously
// (conn.defer) and methods reply later through req.reply(). Everything else is files.

'use strict';

import { access, readfile, lsdir, open, rename, mkdir, rmdir, stat } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as P from 'orbo.ports';
import * as S from 'orbo.switchmode';
import * as U from 'orbo.uciops';
import { role_of } from 'orbo.mesh';
import * as W from 'orbo.wan';
import * as T from 'orbo.tv';	// TV box port (#425)
import * as CB from 'orbo.cables';	// cable health (#393)
import { files } from 'orbo.files';
import { listen_ports } from 'orbo.safeapply';
import * as R from 'orbo.rpc';

const BOARD = getenv('ORBO_BOARD_JSON') ?? '/etc/board.json';
const SYS = '/sys/class/net';

const respond = R.respond, fail = R.fail;
const guard = R.attempt('orbo.ports'), handler = R.deferred('orbo.ports');
const C = R.caller(connect, 10, guard);
const bus = C.bus, acall = C.acall, relay = C.relay;

/* ── request plumbing ────────────────────────────────────────────────── */

/** `uci get` of several configs for the caller's session (committed + staged): done({ config: values }). */
function configs(ctx, names, done, i, out) {
	i ??= 0;
	out ??= {};

	if (i >= length(names))
		return done(out);

	const args = { config: names[i] };

	if (ctx.sid)
		args.ubus_rpc_session = ctx.sid;

	acall(ctx, 'uci', 'get', args, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', `uci get ${names[i]} denied`);

		// A config that does not exist (no dhcp, no orbo yet) reads as empty.
		out[names[i]] = rc == UBUS_STATUS_OK ? (data?.values ?? {}) : null;
		configs(ctx, names, done, i + 1, out);
	});
}

/* ── observations (files only, synchronous and cheap) ─────────────────── */

function board_ports() {
	let board = null;

	try {
		board = json(readfile(BOARD) ?? 'null');
	}
	catch (e) {
		board = null;
	}

	return P.board_ports(board);
}

function orbo_listen_ports() {
	const c = cursor();
	const out = [
		...listen_ports(c.get('uhttpd', 'orbo', 'listen_http')),
		...listen_ports(c.get('uhttpd', 'orbo', 'listen_https')),
	];

	return length(out) ? out : [8888, 8889];
}

function sys(dev, attr) {
	return readfile(`${SYS}/${dev}/${attr}`);
}

function leasefile() {
	let f = null;

	cursor().foreach('dhcp', 'dnsmasq', (s) => { f ??= s.leasefile; });

	return f ?? '/tmp/dhcp.leases';
}

/** Everything the live fields need, read once per call. */
function observe(ports, network) {
	return P.live(ports, readfile, lsdir, orbo_listen_ports(), P.bridge_name(network));
}

/* ── switch mode (#401) ──────────────────────────────────────────────── */

const is_switch = (cfg) => role_of(cfg) == 'switch';

/** The main router's address on a device that is not the router (access point, satellite, switch), or null. */
function gateway() {
	let st = null;

	try {
		st = bus().call('network.interface.satellite', 'status', {});
	}
	catch (e) {
		st = null;
	}

	return filter(st?.route ?? [], (r) => r?.target == '0.0.0.0' && r?.mask == 0)[0]?.nexthop;
}

/** Every port suggests Home on a switch: there is no WAN to guess. */
function suggested(ports, cfg) {
	return is_switch(cfg) ? map(ports, (p) => ({ ...p, suggested: 'lan' })) : ports;
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_list(ctx) {
	const base = board_ports();

	configs(ctx, ['network', 'orbo'], (cfg) => {
		const ports = suggested(P.ordered(P.with_names(base, cfg.orbo), cfg.orbo), cfg);
		const roles = (is_switch(cfg) ? S : P).roles_of(ports, cfg.network);
		const o = observe(ports, cfg.network);
		const uplink = role_of(cfg) in ['off', 'main'] ? null : S.uplink_of(ports, o, gateway(), P.bridge_name(cfg.network));
		const neigh = P.arp_by_dev(o.arp);
		const hosts = P.leases_parse(readfile(leasefile()));
		// The TV box's bridge (#425) has no VLANs: with one port, all its neighbours are behind that one.
		const tv = filter(keys(roles), (d) => roles[d] == 'tv');

		respond(ctx, {
			ports: map(ports, (p) => {
				const link = { carrier: sys(p.device, 'carrier'), speed: sys(p.device, 'speed'), duplex: sys(p.device, 'duplex'),
					rx_bytes: sys(p.device, 'statistics/rx_bytes'), tx_bytes: sys(p.device, 'statistics/tx_bytes') };
				const macs = o.behind[p.device] ?? neigh[p.device] ?? (length(tv) == 1 && tv[0] == p.device ? neigh[T.BRIDGE] : null) ?? [];

				const info = P.port_info(p, roles[p.device], link, macs, hosts, o.here);

				// The cable to the main router: warned about before it is cut (#401).
				if (p.device == uplink)
					info.uplink = true;

				return info;
			}),
		});
	});
}

function m_get_roles(ctx) {
	const ports = board_ports();

	configs(ctx, ['network', 'orbo'], (cfg) => {
		const out = { roles: (is_switch(cfg) ? S : P).roles_of(ports, cfg.network), suggested: P.suggested_of(suggested(ports, cfg)) };
		const tv = is_switch(cfg) ? null : T.read(cfg);

		// The provider of an uplink has a TV service (#425): a port can be the TV box's.
		if (tv)
			out.tv = { ...tv, installed: !!access(T.PROG, 'x') };

		respond(ctx, out);
	});
}

/**
 * mwan3 when the wired uplinks come and go (repeater mode, #182), with the wizard's generator
 * (orbo.wan single_ops): the last wired uplink losing its port leaves the Wi-Fi uplink alone in
 * mwan3 (the others disabled, policy `single`), as the wizard's "Join a Wi-Fi network" does; a port
 * getting `wan` back while no wired uplink was left makes that uplink the single one again.
 */
function mwan3_ops(ports, cfg, roles) {
	if (cfg.mwan3 == null)
		return [];

	const before = P.wired_uplink(ports, cfg.network, P.roles_of(ports, cfg.network));
	const after = P.wired_uplink(ports, cfg.network, roles);
	const b = W.builder(cfg);

	if (before && !after && P.has_wwan(cfg))
		W.single_ops(b, 'wwan');
	else if (!before && after)
		W.single_ops(b, 'wan' in values(roles) ? 'wan' : 'wan2');

	return b.ops();
}

/**
 * setRoles in switch mode (#401). A caller whose port is unknown (on another network, so behind the
 * main router) reaches the switch through the uplink: that port is then protected as theirs.
 */
function switch_roles(ctx, ports, roles, cfg, seen) {
	const uplink = seen ? S.uplink_of(ports, seen, gateway(), P.bridge_name(cfg.network)) : null;
	const bad = S.validate_roles(ports, roles, { request_port: seen?.here ?? uplink, uplink });

	if (bad)
		return fail(ctx, 'invalid', 'invalid port roles, nothing was staged', bad);

	const b = U.builder(cfg);

	P.port_ops(b, ports, S.port_roles(ports, cfg.network, roles), {});
	S.vlan_ops(b, ports, roles);

	const ops = b.ops();

	if (!length(ops))
		return relay(ctx, 'status', {});

	relay(ctx, 'stage', { ops, label: P.LABEL });
}

function m_set_roles(ctx, args) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	const ports = board_ports();
	const roles = args.roles;

	configs(ctx, ['network', 'dhcp', 'firewall', 'wireless', 'mwan3', 'orbo'], (cfg) => {
		const seen = type(roles) == 'object' ? observe(ports, cfg.network) : null;

		if (is_switch(cfg))
			return switch_roles(ctx, ports, roles, cfg, seen);

		const here = seen?.here;
		// A map without a `wan` port is fine when a Wi-Fi uplink exists (committed or staged here).
		let bad = P.validate_roles(ports, roles, here, P.has_wwan(cfg), T.provider_in(cfg)?.uplink);

		for (let x in T.errors(args.tv))
			(bad ??= {})[x[0]] = x[1];

		if (bad)
			return fail(ctx, 'invalid', 'invalid port roles, nothing was staged', bad);

		const ops = P.role_ops(ports, cfg, roles, args.tv);

		if (!length(ops))
			return relay(ctx, 'status', {});

		relay(ctx, 'stage', { ops: [...ops, ...mwan3_ops(ports, cfg, roles)], label: P.LABEL });
	});
}

/* ── cable health (#393): what /usr/libexec/orbo-cables (cron) found ───── */

const F = files({ readfile, open, rename, mkdir, rmdir, stat });
const CABLES = getenv('ORBO_CABLES_DIR') ?? CB.DIR;
const CABLES_DB = getenv('ORBO_CABLES_DB') ?? CB.DB;

function cable_view(st) {
	return CB.view(st, map(board_ports(), (p) => p.device));
}

function m_health(ctx) {
	respond(ctx, cable_view(CB.check_state(F.load(`${CABLES}/state.json`), F.load(CABLES_DB))));
}

function m_reset_health(ctx, args) {
	if (!(args.device in map(board_ports(), (p) => p.device)))
		return fail(ctx, 'not-found', 'no such port', { device: 'not-found' });

	if (!(args.what in ['speed', 'errors']))
		return fail(ctx, 'invalid', 'what must be speed or errors', { what: 'bad-value' });

	mkdir('/tmp/orbo', 0755);
	mkdir(CABLES, 0700);

	// A run of the sampler holds the lock for a fraction of a second.
	if (!F.lock(`${CABLES}/lock`, 300, 20, 100))
		return fail(ctx, 'conflict', 'the ports are being checked');

	let st = null, ok = true;

	try {
		const now = time();

		st = CB.check_state(F.load(`${CABLES}/state.json`), F.load(CABLES_DB));

		if (args.what == 'speed') {
			CB.reset_speed(st, args.device);
			mkdir('/etc/orbo', 0700);
			ok = F.save(CABLES_DB, CB.snapshot(st, now));

			if (ok)
				CB.saved(st, now);
		}
		else
			CB.reset_errors(st, args.device);

		// Without a first run there is no state to keep: the sampler starts from the file.
		if (st.up != null)
			ok = F.save(`${CABLES}/state.json`, st) && ok;
	}
	catch (e) {
		R.log('orbo.ports', e);
		ok = false;
	}

	rmdir(`${CABLES}/lock`);

	if (!ok)
		return fail(ctx, 'unknown', 'cannot write the state of the ports');

	respond(ctx, cable_view(st));
}

return {
	'orbo.ports': {
		list: { args: {}, call: handler(m_list) },
		getRoles: { args: {}, call: handler(m_get_roles) },
		setRoles: { args: { roles: {}, tv: {} }, call: handler(m_set_roles) },
		// cable health (#393)
		health: { args: {}, call: handler(m_health) },
		resetHealth: { args: { device: '', what: '' }, call: handler(m_reset_health) },
	},
};
