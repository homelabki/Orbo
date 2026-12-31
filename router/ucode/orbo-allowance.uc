// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.allowance`, monthly data allowance per uplink (#363, docs/api.md).
//
// The counting, the alerts and the cut-off are done by /usr/libexec/orbo-allowance (cron); this plugin
// reads its state and changes the settings. They live in /etc/config/orbo_allowance, a config nothing
// else writes and safe apply does not stage: saving it at once neither takes along nor disturbs a change
// set that is staged or waiting for Keep, and a rollback does not undo it. No rollback of its own is
// needed: a cut-off only stops traffic through the uplink, never the LAN, Wi-Fi or this UI.

'use strict';

import { readfile, open, stat } from 'fs';
import { cursor } from 'uci';
import * as A from 'orbo.allowance';
import * as P from 'orbo.parental';
import * as R from 'orbo.rpc';
import * as U from 'orbo.uciops';

const DIR = getenv('ORBO_ALLOWANCE_DIR') ?? A.DIR;
const DB = getenv('ORBO_ALLOWANCE_DB') ?? A.DB;
const FILE = `${getenv('ORBO_ROOT') ?? ''}/etc/config/${A.CONFIG}`;

const fail = R.fail;
const guard = R.guard('orbo.allowance');

function load(path) {
	try {
		return json(readfile(path) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

/** The uplinks this router has (network sections that are not disabled). */
function uplinks(c) {
	return filter(A.UPLINKS, (id) => c.get('network', id) == 'interface' && !U.is_off(c.get_all('network', id)));
}

function view() {
	const c = cursor();
	let zone = null;

	c.foreach('system', 'system', (s) => {
		zone ??= s.timezone;
	});

	return A.view(
		A.check_state(load(`${DIR}/state.json`) ?? load(DB)), A.config(c.get_all(A.CONFIG)), uplinks(c),
		P.parse_tz(zone ?? 'UTC0'), time(), !!stat(A.CLOCK), clock(true)[0]
	);
}

/** Runs the script (well under a second: it calls netifd only, never rpcd, which waits here). */
function script(args) {
	return system(`${A.SCRIPT} ${args} </dev/null >/dev/null 2>&1`, 20000) == 0;
}

function m_status() {
	return view();
}

function m_set(req, args) {
	const c = cursor();
	const r = A.check_set(args);

	if (!r[0])
		return fail(req, 'invalid', 'invalid data allowance, nothing changed', r[1]);

	const id = args.uplink;

	if (args.enabled && !(id in uplinks(c)))
		return fail(req, 'not-found', `no uplink ${id}`, { uplink: 'not-found' });

	if (!stat(FILE)) {
		const f = open(FILE, 'w', 0600);

		if (f)
			f.close();
	}

	if (c.get(A.CONFIG, id) != 'uplink')
		c.set(A.CONFIG, id, 'uplink');

	for (let k, v in r[0])
		c.set(A.CONFIG, id, k, v);

	if (!c.commit(A.CONFIG))
		return fail(req, 'unknown', `cannot save ${FILE}`);

	if (!script(r[1] != null ? `correct ${id} ${r[1]}` : 'refresh'))
		return fail(req, 'unknown', 'saved, but the count could not be updated: it will be within a minute');

	return view();
}

function m_lift(req, args) {
	const id = args.uplink;

	if (!(id in A.UPLINKS))
		return fail(req, 'invalid', 'uplink must be wan, wan2 or wwan', { uplink: 'bad-value' });

	if (!A.config(cursor().get_all(A.CONFIG))[id])
		return fail(req, 'not-found', `no data allowance on ${id}`, { uplink: 'not-found' });

	if (!script(`${args.lifted === true ? 'lift' : 'unlift'} ${id}`))
		return fail(req, 'unknown', 'the cut-off could not be changed');

	return view();
}

return {
	'orbo.allowance': {
		status: { args: {}, call: guard(m_status) },
		set: {
			args: { uplink: '', enabled: false, limit_mb: 0, reset_day: 0, cutoff: false, correct: false, used_mb: 0 },
			call: guard(m_set),
		},
		lift: { args: { uplink: '', lifted: false }, call: guard(m_lift) },
	},
};
