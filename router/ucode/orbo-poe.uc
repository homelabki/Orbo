// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.poe` (#402, docs/api.md): Power over Ethernet, on hardware OpenWrt drives
// through ubus `poe` (realtek-poe). Pure logic in router/lib/orbo/poe.uc.
//
//   status    the ports, their power and the total; `available: false` without PoE: the UI shows nothing
//   setPort   power on or off for good: stages /etc/config/poe through orbo.apply (safe apply), nothing restarts
//   restart   cuts the power of a port for a few seconds: router/libexec/orbo-poe, in the background
//
// Cutting the port of the caller's connection or of the main router is refused unless `force` is true.

'use strict';

import * as fs from 'fs';
import { connect } from 'ubus';
import * as E from 'orbo.poe';
import * as R from 'orbo.rpc';

const respond = R.respond, fail = R.fail;
const guard = R.attempt('orbo.poe'), handler = R.deferred('orbo.poe');
const C = R.caller(connect, 10, guard);
const acall = C.acall;

const restarting = () => fs.lsdir(E.DIR) ?? [];

/** done(info, config): ubus `poe info`, null without the daemon, and /etc/config/poe as session `sid` sees it. */
function read(ctx, sid, done) {
	acall(ctx, 'poe', 'info', {}, (rc, info) => {
		if (rc != UBUS_STATUS_OK || type(info?.ports) != 'object')
			return done(null, {});

		acall(ctx, 'uci', 'get', { config: 'poe', ...(sid ? { ubus_rpc_session: sid } : {}) }, (rc, data) => {
			if (rc == UBUS_STATUS_PERMISSION_DENIED)
				return fail(ctx, 'permission-denied', 'uci get poe denied');

			done(info, rc == UBUS_STATUS_OK ? (data?.values ?? {}) : {});
		});
	});
}

function m_status(ctx) {
	read(ctx, ctx.sid, (info, cfg) => respond(ctx, E.view(info, cfg, restarting())));
}

/** next(info, config) once `args.port` is a port with PoE. */
function with_port(ctx, sid, args, next) {
	read(ctx, sid, (info, cfg) => {
		if (!E.valid_name(args.port) || info?.ports?.[args.port] == null)
			return fail(ctx, 'not-found', 'no such PoE port', { port: 'not-found' });

		next(info, cfg);
	});
}

/** next() when cutting the power of the port is safe, or was confirmed. */
function confirmed(ctx, args, next) {
	if (args.force === true)
		return next();

	acall(ctx, 'orbo.ports', 'list', ctx.sid ? { ubus_rpc_session: ctx.sid } : {}, (rc, data) => {
		const why = E.risk(rc == UBUS_STATUS_OK ? data?.ports : null, args.port);

		if (why)
			return fail(ctx, 'invalid', 'this port may carry your connection: confirm with force', { port: why });

		next();
	});
}

function m_set_port(ctx, args) {
	if (!R.need_session(ctx))
		return;

	if (type(args.enabled) != 'bool')
		return fail(ctx, 'invalid', 'enabled must be true or false', { enabled: 'bad-value' });

	with_port(ctx, ctx.sid, args, (info, cfg) => {
		const go = () => {
			const ops = E.enable_ops(cfg, args.port, args.enabled);

			if (!length(ops))
				return C.relay(ctx, 'status', {});

			C.relay(ctx, 'stage', { ops, label: `PoE ${args.port}` });
		};

		if (args.enabled)
			return go();

		confirmed(ctx, args, go);
	});
}

function m_restart(ctx, args) {
	// The running config, not what is staged: the daemon only turns on a port its config lets give power.
	with_port(ctx, null, args, (info, cfg) => {
		if (!E.enabled(cfg, args.port))
			return fail(ctx, 'invalid', 'PoE is off on this port', { port: 'off' });

		confirmed(ctx, args, () => {
			const file = `${E.DIR}/${args.port}`;

			if (fs.stat(file))
				return fail(ctx, 'conflict', 'this port is already restarting');

			// Written first: from here on, cron turns the port on even if the job never runs.
			fs.mkdir('/var/run/orbo', 0700);
			fs.mkdir(E.DIR, 0700);

			// Not through a temporary file: cron would take it for a port. Half written, it counts as due.
			const f = fs.open(file, 'w', 0600);

			if (!f?.write(sprintf('%J', { due: clock(true)[0] + E.DUE })))
				return fail(ctx, 'unknown', `cannot write ${file}`);

			f.close();

			system(`${E.RUNNER} restart ${args.port} </dev/null >/dev/null 2>&1 &`);
			respond(ctx, E.view(info, cfg, restarting()));
		});
	});
}

const SID = { ubus_rpc_session: '' };

return {
	'orbo.poe': {
		status: { args: { ...SID }, call: handler(m_status) },
		setPort: { args: { port: '', enabled: false, force: false, ...SID }, call: handler(m_set_port) },
		restart: { args: { port: '', force: false, ...SID }, call: handler(m_restart) },
	},
};
