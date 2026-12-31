// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.history`, the change history (#399, docs/api.md).
//
// orbo.apply writes the history when a change set is kept; this plugin reads it, notices files
// changed outside Orbo since (nothing is written for that), says for each entry whether it can be
// undone, and stages an undo through orbo.apply in the caller's session: it is then reviewed, applied
// with rollback and kept like any other change. rpcd serves `uci` and `orbo.apply` from this very
// process, so calls to them are deferred. No daemon.

'use strict';

import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as B from 'orbo.backup';
import * as H from 'orbo.history';
import * as L from 'orbo.safeapply';
import * as R from 'orbo.rpc';
import { files } from 'orbo.files';

const FILE = getenv('ORBO_HISTORY_FILE') ?? H.FILE;
const STATE_DIR = getenv('ORBO_STATE_DIR') ?? '/var/run/orbo';
const CONFIG_DIR = '/etc/config';
const BACKUPS = getenv('ORBO_BACKUP_DIR') ?? B.FLASH_DIR;
const LIMIT_MAX = H.MAX_ENTRIES;

const F = files(fs);
const respond = R.respond, fail = R.fail, handler = R.deferred('orbo.history');
const C = R.caller(connect, 10, R.attempt('orbo.history'));

/** Is a change set waiting for Keep? Its files are then neither the old nor the new settings. */
function confirming() {
	return F.load(`${STATE_DIR}/apply.json`)?.state == 'confirming';
}

/** An outside change not in the history yet: noticed on each look, stored with the next kept change. */
function noticed(h) {
	if (!length(h.seen) || confirming())
		return null;

	const configs = H.outside_configs(h.seen, H.parse_sums(F.run(H.sums_cmd(CONFIG_DIR))[0])), mtimes = {};

	for (let c in configs)
		mtimes[c] = fs.stat(`${CONFIG_DIR}/${c}`)?.mtime;

	return H.outside_entry(configs, mtimes, h.entries[-1]?.t, time());
}

/** Committed configs, read once each; null when the file is not there. */
function reader() {
	const c = cursor(CONFIG_DIR, `${STATE_DIR}/no-delta`), have = {};

	return (name) => {
		if (!(name in have))
			have[name] = c.get_all(name);

		return have[name];
	};
}

/** Ids of the backups still there (orbo.backup), for the link from an entry to the copy taken before it. */
function backup_ids() {
	const m = B.usb_mount(fs.readfile('/proc/mounts')), out = [];

	for (let dir in [BACKUPS, ...(m ? [`${m}/${B.USB_SUB}`] : [])])
		for (let e in B.entries_of(F.load(`${dir}/index.json`)))
			push(out, e.id);

	return out;
}

function m_list(ctx, args) {
	const fields = {};

	if (args.before != null && (type(args.before) != 'int' || args.before < 0))
		fields.before = 'bad-value';

	if (args.limit != null && (type(args.limit) != 'int' || args.limit < 0 || args.limit > LIMIT_MAX))
		fields.limit = 'out-of-range';

	if (length(fields))
		return fail(ctx, 'invalid', 'invalid page', fields);

	const h = H.create(fs, FILE).read();

	respond(ctx, H.page(h.entries, noticed(h), args.before, args.limit || H.PAGE, reader(), backup_ids()));
}

function m_undo(ctx, args) {
	if (!R.need_session(ctx))
		return;

	if (type(args.id) != 'int')
		return fail(ctx, 'invalid', 'id required', { id: 'required' });

	const label = args.label ?? '';

	if (type(label) != 'string' || length(label) > L.MAX_LABEL)
		return fail(ctx, 'invalid', 'label too long', { label: 'too-long' });

	if (confirming())
		return fail(ctx, 'conflict', 'a change set is waiting for confirmation');

	const sid = ctx.sid;
	const call = (object, method, a, cb) => C.acall(ctx, object, method, { ...a, ubus_rpc_session: sid }, cb);
	const relay = (rc, data) => data?.error
		? respond(ctx, data, rc)
		: fail(ctx, 'unknown', `orbo.apply failed (ubus status ${rc})`);

	// An undo stands alone: mixed with other pending changes, nobody could tell what is being undone.
	call('uci', 'changes', {}, (rc, data) => {
		if (rc != UBUS_STATUS_OK)
			return fail(ctx, R.kind_of(rc), `uci changes failed (ubus status ${rc})`);

		if (length(data?.changes))
			return fail(ctx, 'conflict', 'other changes are pending', { changes: 'pending' });

		const h = H.create(fs, FILE).read();
		const plan = H.plan_for(h.entries, noticed(h), args.id, reader());

		if (!plan)
			return fail(ctx, 'not-found', 'no such entry', { id: 'not-found' });

		if (plan.reason)
			return fail(ctx, 'invalid', `cannot be undone: ${plan.reason}`, { id: plan.reason });

		const stage = (ops, cb) => call('orbo.apply', 'stage', { ops, ...(length(label) ? { label } : {}) }, (rc, data) => {
			if (rc == UBUS_STATUS_OK)
				return cb(data);

			// Half an undo is never left staged.
			call('orbo.apply', 'discard', {}, () => relay(rc, data));
		});

		stage(plan.ops, (status) => {
			// Removed sections come back at the end: put those that were not last at their rank.
			const back = filter(plan.places, (p) => p.rank != null), configs = [];

			for (let p in back)
				if (!(p.config in configs))
					push(configs, p.config);

			if (!length(configs))
				return respond(ctx, status);

			const views = {}, orders = [];
			let next = null;

			next = (i) => {
				if (i < length(configs))
					return call('uci', 'get', { config: configs[i] }, (rc, data) => {
						views[configs[i]] = data?.values ?? {};
						next(i + 1);
					});

				call('uci', 'changes', {}, (rc, data) => {
					for (let c in configs) {
						const types = {}, mine = filter(plan.places, (p) => p.config == c);
						const anon = map(filter(data?.changes?.[c] ?? [], (e) => e[0] == 'add'), (e) => e[1]);

						for (let n, s in views[c])
							types[n] = s['.type'];

						const added = map(mine, (p) => ({ ...p, name: p.name ?? shift(anon) }));
						const order = H.placed(L.sim_of(views[c]).order, types, added);

						if (order)
							push(orders, { op: 'order', config: c, sections: order });
					}

					if (!length(orders))
						return respond(ctx, status);

					stage(orders, (s2) => respond(ctx, s2));
				});
			};

			next(0);
		});
	});
}

return {
	'orbo.history': {
		list: { args: { before: 0, limit: 0 }, call: handler(m_list) },
		undo: { args: { id: 0, label: '' }, call: handler(m_undo) },
	},
};
