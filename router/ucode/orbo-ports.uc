// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.ports`, Ethernet ports and their roles (docs/api.md).
//
// The port layout comes from /etc/board.json, link state from sysfs, what is behind each port from
// the bridge FDB and the neighbour table. Roles are read from and written to `network` (plus
// `dhcp`/`firewall` for guest and IoT) by the pure module orbo.ports (router/lib/orbo/ports.uc).
// setRoles never writes UCI itself: it stages through `orbo.apply stage`, so the change goes
// through safe apply (apply with rollback → keep) like any other.
//
// rpcd serves `uci` and `orbo.apply` from this same process, so both are called asynchronously
// (conn.defer) and methods reply later through req.reply(). Everything else is files.

'use strict';

import { readfile, lsdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as P from 'orbo.ports';
import { listen_ports } from 'orbo.safeapply';

const BOARD = getenv('ORBO_BOARD_JSON') ?? '/etc/board.json';
const SYS = '/sys/class/net';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'timeout': UBUS_STATUS_TIMEOUT,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (same shape as orbo-apply.uc) ───────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout).
	}
}

function fail(ctx, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		warn(`orbo.ports: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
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

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		guard(ctx, () => fn(ctx, req.args ?? {}));

		return ctx.done ? null : req.defer();
	};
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

/** Bridge port number → member device, from /sys/class/net/br-lan/brif/<dev>/port_no. */
function brif() {
	const out = {};

	for (let d in lsdir(`${SYS}/${P.BRIDGE}/brif`) ?? []) {
		const n = hex(trim(readfile(`${SYS}/${P.BRIDGE}/brif/${d}/port_no`) ?? ''));

		if (type(n) == 'int')
			out[n] = d;
	}

	return out;
}

function leasefile() {
	let f = null;

	cursor().foreach('dhcp', 'dnsmasq', (s) => { f ??= s.leasefile; });

	return f ?? '/tmp/dhcp.leases';
}

/** Everything the live fields need, read once per call. */
function observe(ports) {
	const arp = P.arp_parse(readfile('/proc/net/arp'));
	const behind = P.fdb_by_dev(P.fdb_parse(readfile(`${SYS}/${P.BRIDGE}/brforward`)), brif());
	const lp = orbo_listen_ports();
	const peers = [...P.tcp_peers(readfile('/proc/net/tcp'), lp), ...P.tcp_peers(readfile('/proc/net/tcp6'), lp)];

	return { arp, behind, here: P.request_port(ports, peers, arp, behind) };
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_list(ctx) {
	const base = board_ports();

	configs(ctx, ['network', 'orbo'], (cfg) => {
		const ports = P.with_names(base, cfg.orbo);
		const roles = P.roles_of(ports, cfg.network);
		const o = observe(ports);
		const neigh = P.arp_by_dev(o.arp);
		const hosts = P.leases_parse(readfile(leasefile()));

		respond(ctx, {
			ports: map(ports, (p) => {
				const link = { carrier: sys(p.device, 'carrier'), speed: sys(p.device, 'speed'), duplex: sys(p.device, 'duplex') };
				const macs = o.behind[p.device] ?? neigh[p.device] ?? [];

				return P.port_info(p, roles[p.device], link, macs, hosts, o.here);
			}),
		});
	});
}

function m_get_roles(ctx) {
	const ports = board_ports();

	configs(ctx, ['network'], (cfg) => {
		respond(ctx, { roles: P.roles_of(ports, cfg.network), suggested: P.suggested_of(ports) });
	});
}

/** Replies with orbo.apply's answer (ApplyStatus, or its error body and status). */
function relay(ctx, method, args) {
	acall(ctx, 'orbo.apply', method, { ...args, ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_OK)
			return respond(ctx, data);

		if (data?.error)
			return respond(ctx, data, rc);

		fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
	});
}

function m_set_roles(ctx, args) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	const ports = board_ports();
	const roles = args.roles;
	const bad = P.validate_roles(ports, roles, type(roles) == 'object' ? observe(ports).here : null);

	if (bad)
		return fail(ctx, 'invalid', 'invalid port roles, nothing was staged', bad);

	configs(ctx, ['network', 'dhcp', 'firewall'], (cfg) => {
		const ops = P.role_ops(ports, cfg, roles);

		if (!length(ops))
			return relay(ctx, 'status', {});

		relay(ctx, 'stage', { ops, label: P.LABEL });
	});
}

return {
	'orbo.ports': {
		list: { args: {}, call: handler(m_list) },
		getRoles: { args: {}, call: handler(m_get_roles) },
		setRoles: { args: { roles: {} }, call: handler(m_set_roles) },
	},
};
