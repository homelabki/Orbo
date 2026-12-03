// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.upnp` (#51, docs/api.md › orbo.upnp).
//
// UPnP / NAT-PMP is miniupnpd's job (package `miniupnpd-nftables`, optional). Turning it on or off is
// a UCI change (`upnpd.<section>.enabled`) that the UI stages through orbo.apply like any other;
// this plugin only reads what miniupnpd is doing and clears the ports devices opened:
// - status: installed, enabled (committed config), running, and the mappings from its lease file;
// - clear: stop miniupnpd, empty the lease file, flush its nftables chains, start it again when enabled.
// Devices open their ports again when they need them. No daemon of Orbo's own; the only processes
// started are miniupnpd's init script and `nft`.

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as U from 'orbo.upnp';
import { proc } from 'orbo.proc';

const P = proc(fs);

/** miniupnpd's nftables chains (in fw4's table), flushed by clear in case its stop left rules. */
const CHAINS = ['upnp_forward', 'upnp_prerouting', 'upnp_postrouting'];

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, kind == 'not-found' ? UBUS_STATUS_NOT_FOUND : UBUS_STATUS_UNKNOWN_ERROR);
	return null;
}

function guarded(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.upnp: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function config() {
	let first = null;

	cursor().foreach('upnpd', 'upnpd', (s) => { first ??= s; });
	return U.settings(first);
}

const installed = () => !!fs.access(U.INIT);
/** A miniupnpd process, by executable (#241: a `pidof` subprocess from rpcd proved unreliable). */
const running = () => P.find_exe(P.real(U.DAEMON)) != null;

function status() {
	if (!installed())
		return { installed: false, enabled: false, running: false, mappings: [] };

	const c = config();
	const on = running();

	return {
		installed: true,
		enabled: c.enabled,
		running: on,
		// A stopped miniupnpd has no mappings in force, whatever its file still says.
		mappings: on ? U.parse_leases(fs.readfile(c.lease_file), time()) : [],
	};
}

function m_status(req) {
	return status();
}

function m_clear(req) {
	if (!installed())
		return fail(req, 'not-found', 'miniupnpd is not installed', { package: 'not-found' });

	const c = config();
	const cleared = length(U.parse_leases(fs.readfile(c.lease_file)));

	system(`${U.INIT} stop >/dev/null 2>&1`);

	if (fs.access(c.lease_file))
		fs.writefile(c.lease_file, '');

	for (let chain in CHAINS)
		system(`nft flush chain inet fw4 ${chain} >/dev/null 2>&1`);

	if (c.enabled)
		system(`${U.INIT} start >/dev/null 2>&1`);

	return { ...status(), cleared };
}

return {
	'orbo.upnp': {
		status: { args: {}, call: guarded(m_status) },
		clear: { args: {}, call: guarded(m_clear) },
	},
};
