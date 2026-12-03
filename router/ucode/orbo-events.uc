// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.events`, the event recorder (#63, docs/api.md).
//
// Events come from two places, both without a daemon:
// - the RAM ring buffer /tmp/orbo/events (router/lib/orbo/eventlog.uc), written by the hotplug
//   scripts (iface, dhcp, net → /usr/libexec/orbo-event) and by orbo.apply;
// - logd, read on demand (`log read`) when the UI asks, parsed for firewall blocks and mwan3
//   failover (router/lib/orbo/events.uc). Nothing from logd is copied into the buffer.
// logd is its own process, so the synchronous ubus call is fine here (unlike rpcd's `uci`).

'use strict';

import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as E from 'orbo.events';
import * as EL from 'orbo.eventlog';
import * as W from 'orbo.wan';

const DIR = getenv('ORBO_EVENTS_DIR') ?? EL.DIR;

/** logd lines read per call: the default 64 KiB log holds fewer. */
const LOG_LINES = 2000;

let conn = null;

function bus() {
	conn ??= connect(null, 5);
	return conn;
}

function store() {
	return EL.create(fs, DIR);
}

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, kind == 'invalid' ? UBUS_STATUS_INVALID_ARGUMENT : UBUS_STATUS_UNKNOWN_ERROR);
	return null;
}

/** The uplinks right now (orbo.wan `overview` without modems), or null. */
function uplinks() {
	try {
		const dump = bus().call('network.interface', 'dump');

		return dump ? W.live_overview(fs, cursor(), dump) : null;
	}
	catch (e) {
		return null;
	}
}

function log_events() {
	let reply = null;

	try {
		reply = bus().call('log', 'read', { lines: LOG_LINES, stream: false, oneshot: true });
	}
	catch (e) {
		conn = null;
		reply = null;
	}

	const events = E.parse_log(reply);

	// One Internet unless dual WAN (#217): mwan3's offline lines of an uplink not in use are dropped.
	for (let e in events)
		if (e.type == 'wan-failover')
			return E.for_uplinks(events, uplinks());

	return events;
}

function all_events() {
	return [...store().read(), ...log_events()];
}

function guarded(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.events: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function m_list(req, args) {
	const q = E.query(args);

	if (q.fields)
		return fail(req, 'invalid', 'invalid filter', q.fields);

	return E.select(all_events(), q);
}

function m_summary(req, args) {
	let since = args.since;

	if (since != null && since != 0 && (type(since) != 'int' || since < 0))
		return fail(req, 'invalid', 'invalid since', { since: 'bad-value' });

	if (!since)
		since = time() - E.SUMMARY_WINDOW;

	return E.summary(all_events(), since);
}

return {
	'orbo.events': {
		list: { args: { type: [], client: '', since: 0, limit: 0 }, call: guarded(m_list) },
		summary: { args: { since: 0 }, call: guarded(m_summary) },
	},
};
