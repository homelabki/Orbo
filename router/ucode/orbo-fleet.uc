// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.fleet` (#79, docs/api.md › orbo.fleet).
//
// The other Orbo routers the Routers screen shows: id, name and address, in /etc/orbo/fleet.json
// (kept by sysupgrade). Nothing secret is stored: the browser signs into each router through that
// router's own /ubus and keeps its session in the tab. A list entry changes nothing on the network,
// so it is written at once (atomically), not through safe apply, like `orbo.clients rename`.

'use strict';

import { readfile, open, rename, mkdir } from 'fs';
import * as F from 'orbo.fleet';

const DIR = getenv('ORBO_FLEET_DIR') ?? '/etc/orbo';
const FILE = `${DIR}/fleet.json`;

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

function fail(req, e) {
	const error = { kind: e.kind, message: e.message };

	if (e.fields)
		error.fields = e.fields;

	req.reply({ error }, STATUS[e.kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
	return null;
}

function guarded(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.fleet: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, { kind: 'unknown', message: `${e}` });
		}
	};
}

const state = () => F.load(readfile(FILE));

function save(st) {
	mkdir(DIR, 0700);

	const tmp = `${FILE}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(F.dump(st));
	f.close();

	return rename(tmp, FILE);
}

/** Runs a change on the list and saves it; replies with what `fn` returned or its error. */
function change(req, fn) {
	const st = state();
	const r = fn(st);

	if (r.error)
		return fail(req, r.error);

	if (!save(st))
		return fail(req, { kind: 'unknown', message: `cannot write ${FILE}` });

	return r.router;
}

function m_list(req) {
	return { routers: state().routers };
}

function m_add(req, args) {
	return change(req, (st) => F.add(st, args, time()));
}

function m_rename(req, args) {
	return change(req, (st) => F.rename(st, args.id, args.name));
}

function m_remove(req, args) {
	return change(req, (st) => F.remove(st, args.id));
}

return {
	'orbo.fleet': {
		list: { args: {}, call: guarded(m_list) },
		add: { args: { address: '', name: '' }, call: guarded(m_add) },
		rename: { args: { id: '', name: '' }, call: guarded(m_rename) },
		remove: { args: { id: '' }, call: guarded(m_remove) },
	},
};
