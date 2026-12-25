// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.approval`, device approval (#358, docs/api.md).
//
// `status` reads the state the one-shot script left in RAM. `setEnabled` is staged through
// `orbo.apply stage` with the caller's session (safe apply); procd runs the script when it is applied or
// rolled back. `approve`, `revoke` and `restart` take effect at once, by running the script: they only
// decide who reaches the Internet, never who reaches the router, so nobody can be locked out of Orbo.
// Pure logic is in router/lib/orbo/approval.uc, all writes in router/libexec/orbo-approval. No daemon.

'use strict';

import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as A from 'orbo.approval';
import * as R from 'orbo.rpc';

const respond = R.respond, fail = R.fail, need_session = R.need_session;
const guard = R.attempt('orbo.approval'), handler = R.deferred('orbo.approval');
const B = R.caller(connect, 10, guard);
const RUN_TIMEOUT = 25000;

function mode() {
	const c = cursor();
	let dump = null;

	try {
		dump = B.bus().call('network.interface', 'dump');
	}
	catch (e) {
		B.drop();
	}

	return A.mode_of({ orbo: c.get_all('orbo'), network: c.get_all('network') }, dump);
}

function status_out() {
	const st = A.parse_state(fs.readfile(A.STATE));
	const m = mode();
	const out = {
		supported: !m,
		enabled: cursor().get('orbo', 'approval', 'enabled') == '1',
		active: st?.active === true,
		approved: length(st?.macs ?? {}),
		networks: st?.networks ?? [],
	};

	if (m)
		out.mode = m;

	for (let k in ['reason', 'error'])
		if (type(st?.[k]) == 'string')
			out[k] = st[k];

	return out;
}

function m_status(ctx) {
	respond(ctx, status_out());
}

function m_set_enabled(ctx, args) {
	if (!need_session(ctx))
		return;

	if (type(args.enabled) != 'bool')
		return fail(ctx, 'invalid', 'enabled must be true or false', { enabled: args.enabled == null ? 'required' : 'bad-value' });

	if (args.enabled && mode())
		return fail(ctx, 'invalid', 'this router does not route the home network', { enabled: 'not-allowed' });

	B.acall(ctx, 'uci', 'get', { config: 'orbo', ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', 'uci get orbo denied');

		// The marker makes the sync approve the devices known at the moment the change is applied.
		fs.mkdir('/tmp/orbo', 0755);
		fs.mkdir(A.DIR, 0700);

		if (args.enabled) {
			const f = fs.open(A.SEED, 'w', 0600);

			if (!f)
				return fail(ctx, 'unknown', `cannot write ${A.SEED}`);

			f.write('1\n');
			f.close();
		}
		else
			fs.unlink(A.SEED);

		const label = type(args.label) == 'string' && length(args.label) ? substr(args.label, 0, 120)
			: args.enabled ? 'Approve new devices: on' : 'Approve new devices: off';

		B.relay(ctx, 'stage', { ops: A.enable_ops(data?.values, args.enabled), label });
	});
}

/** Runs the script and answers with the new status. */
function run(ctx, cmd) {
	switch (system(`${A.SCRIPT} ${cmd} </dev/null >/dev/null 2>&1`, RUN_TIMEOUT)) {
	case A.EXIT.ok:
		return respond(ctx, status_out());
	case A.EXIT.no_list:
		return fail(ctx, 'conflict', 'the list of approved devices is missing or damaged');
	case A.EXIT.write:
		return fail(ctx, 'unknown', `cannot write ${A.LIST}`);
	case A.EXIT.last:
		return fail(ctx, 'invalid', 'the last approved device cannot be removed', { mac: 'last' });
	case A.EXIT.full:
		return fail(ctx, 'invalid', 'too many approved devices', { mac: 'too-many' });
	default:
		return fail(ctx, 'unknown', A.parse_state(fs.readfile(A.STATE))?.error ?? 'orbo-approval failed');
	}
}

function changer(cmd) {
	return (ctx, args) => {
		const mac = A.mac_of(args.mac);

		if (!mac)
			return fail(ctx, 'invalid', 'mac must be a MAC address', { mac: args.mac ? 'bad-value' : 'required' });

		run(ctx, `${cmd} ${mac}`);
	};
}

function m_restart(ctx) {
	run(ctx, 'restart');
}

return {
	'orbo.approval': {
		status: { args: {}, call: handler(m_status) },
		setEnabled: { args: { enabled: true, label: '' }, call: handler(m_set_enabled) },
		approve: { args: { mac: '' }, call: handler(changer('approve')) },
		revoke: { args: { mac: '' }, call: handler(changer('revoke')) },
		restart: { args: {}, call: handler(m_restart) },
	},
};
