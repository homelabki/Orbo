// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.pubip`, what is known about each uplink's address as the Internet
// sees it (#426, docs/api.md). It asks nothing by itself: `lookup` starts the one-shot runner
// /usr/libexec/orbo-pubip detached, `status` reads what it left in RAM (/tmp/orbo/pubip).

'use strict';

import { readfile, open, rename, mkdir, stat } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as P from 'orbo.pubip';
import * as R from 'orbo.rpc';
import { files } from 'orbo.files';

const F = files({ readfile, open, rename });
const DIR = getenv('ORBO_PUBIP_DIR') ?? P.DIR;
const RUNNER = getenv('ORBO_PUBIP_BIN') ?? '/usr/libexec/orbo-pubip';
const APPLY = `${getenv('ORBO_STATE_DIR') ?? '/var/run/orbo'}/apply.json`;

const fail = R.fail;
const guard = R.guard('orbo.pubip');

let conn = null;

function dump() {
	conn ??= connect(null, 5);

	const d = conn?.call('network.interface', 'dump');

	if (!d)
		conn = null;

	return d;
}

function is_running(id, now) {
	const s = stat(`${DIR}/${id}.run`);

	return !!s && now - s.mtime < P.STALE;
}

function view() {
	const c = cursor(), cfg = P.settings(c.get_all('orbo', 'pubip')), d = dump(), now = time();
	const lines = [];

	for (let id in P.UPLINKS)
		if (c.get('network', id) == 'interface')
			push(lines, P.view_line(cfg, id, F.load(`${DIR}/${id}.json`), P.line_of(d, id), is_running(id, now), now));

	return { auto: cfg.auto, service: cfg.service, lines };
}

/** Detached: the shell backgrounds the runner and returns at once. */
function start(args) {
	system(`${RUNNER} ${args} </dev/null >/dev/null 2>&1 &`);
}

function m_status(req) {
	return view();
}

function m_lookup(req, args) {
	const id = args.interface;

	if (!(id in P.UPLINKS))
		return fail(req, 'invalid', 'interface must be wan, wan2 or wwan', { interface: 'bad-value' });

	if (cursor().get('network', id) != 'interface')
		return fail(req, 'not-found', `no uplink "${id}"`, { interface: 'not-found' });

	if (!is_running(id, time())) {
		mkdir('/tmp/orbo', 0700);
		mkdir(DIR, 0700);
		F.save(`${DIR}/${id}.run`, { started: time() });
		start(`run ${id}`);
	}

	return view();
}

function m_configure(req, args) {
	if (type(args.auto) != 'bool')
		return fail(req, 'invalid', 'auto must be true or false', { auto: 'required' });

	// A rollback would put /etc/config/orbo back as it was, and this setting with it.
	const ap = F.load(APPLY);

	if (ap?.state == 'confirming' && clock(true)[0] < (ap.deadline ?? 0) + 5)
		return fail(req, 'conflict', 'a change waits for Keep: keep or revert it first');

	const c = cursor();

	if (c.get('orbo', 'pubip') != 'pubip')
		c.set('orbo', 'pubip', 'pubip');

	c.set('orbo', 'pubip', 'auto', args.auto ? '1' : '0');

	if (!c.commit('orbo'))
		return fail(req, 'unknown', 'cannot save /etc/config/orbo');

	if (args.auto)
		start('all');

	return view();
}

return {
	'orbo.pubip': {
		status: { args: {}, call: guard(m_status) },
		lookup: { args: { interface: '' }, call: guard(m_lookup) },
		configure: { args: { auto: false }, call: guard(m_configure) },
	},
};
