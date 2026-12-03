// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// UPnP (#51): pure helpers for router/ucode/orbo-upnp.uc, unit-tested on the host.
//
// miniupnpd (package `miniupnpd-nftables`) keeps the ports devices opened in its lease file, one
// mapping per line: `PROTO:EXT_PORT:INT_ADDR:INT_PORT:EXPIRES:DESCRIPTION` (EXPIRES is a Unix time,
// 0 = no expiry; releases before 2.0 write no EXPIRES field). The description may contain ':'.

'use strict';

const INIT = '/etc/init.d/miniupnpd';
const DAEMON = '/usr/sbin/miniupnpd';
const LEASE_FILE = '/var/run/miniupnpd.leases';
/** Mappings returned at most (miniupnpd's own default limit is far lower in practice). */
const MAX_MAPPINGS = 256;
/** Description characters kept. */
const MAX_DESC = 64;

const IPV4 = /^(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}$/;

function port(v) {
	if (!match(v, /^[0-9]{1,5}$/))
		return null;

	const n = int(v);

	return n >= 1 && n <= 65535 ? n : null;
}

/**
 * The lease file's mappings, in file order: `{ proto, ext_port, ip, port, description, expires? }`.
 * Malformed lines and mappings that expired before `now` (when given) are skipped.
 */
function parse_leases(text, now) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		line = trim(line);

		if (line == '' || length(out) >= MAX_MAPPINGS)
			continue;

		const p = split(line, ':');

		if (length(p) < 4)
			continue;

		const proto = uc(p[0]);
		const ext_port = port(p[1]), int_port = port(p[3]);

		if ((proto != 'TCP' && proto != 'UDP') || ext_port == null || int_port == null || !match(p[2], IPV4))
			continue;

		let expires = null, desc;

		if (length(p) >= 6 && match(p[4], /^[0-9]+$/)) {
			expires = int(p[4]);
			desc = join(':', slice(p, 5));
		}
		else {
			desc = join(':', slice(p, 4));
		}

		if (expires == 0)
			expires = null;

		if (expires != null && now != null && expires <= now)
			continue;

		const m = { proto, ext_port, ip: p[2], port: int_port, description: substr(desc, 0, MAX_DESC) };

		if (expires != null)
			m.expires = expires;

		push(out, m);
	}

	return out;
}

/**
 * Settings from the first `upnpd` section of /etc/config/upnpd (a uci `get_all` of it, or null):
 * `{ section, enabled, lease_file }`. miniupnpd runs only with `enabled '1'`.
 */
function settings(s) {
	const file = s?.upnp_lease_file;

	return {
		section: s?.['.name'] ?? null,
		enabled: s?.enabled == '1',
		lease_file: type(file) == 'string' && match(file, /^\/[A-Za-z0-9._\/-]+$/) ? file : LEASE_FILE,
	};
}

export { INIT, DAEMON, LEASE_FILE, MAX_MAPPINGS, parse_leases, settings };
