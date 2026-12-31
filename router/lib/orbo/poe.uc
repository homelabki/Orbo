// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Power over Ethernet (#402): pure logic over ubus `poe`, the object of OpenWrt's realtek-poe daemon
// (github.com/Hurricos/realtek-poe, read at v1.3.2, the version in the 25.12 packages feed).
//   poe info     { firmware, mcu?, budget, consumption, ports: { <device>: { priority, mode?, status,
//                consumption? } } }; polled from the controller every 2 s. `consumption` (W) is left out at 0.
//   poe manage   { port, enable: bool }: power on or off now, until the next reload. Does nothing, without an
//                error, for a port whose config says off. Before v1.3.2 a success answers status 12: only `info`
//                tells whether it worked.
//   poe reload   reads the `port` sections again and sends them all; /etc/init.d/poe calls it on every change of
//                /etc/config/poe. Not the budget, which is read when the daemon starts.
// /etc/config/poe: `global` (budget, guard), one `port` per port (id, name, enable, priority, poe_plus).
// Used by router/ucode/orbo-poe.uc and router/libexec/orbo-poe. No I/O.
// Installed as /usr/share/ucode/orbo/poe.uc, imported as 'orbo.poe'.

'use strict';

import * as U from 'orbo.uciops';

const RUNNER = '/usr/libexec/orbo-poe';
/** One file per port being restarted, in RAM: whatever happens to the job, cron finds it and turns the port on. */
const DIR = '/var/run/orbo/poe';
/** Seconds without power: enough for the capacitors of an access point or a camera. */
const OFF = 8;
/** Seconds after which another run may turn the port on: the job itself is done well before. */
const DUE = 25;

const STATES = {
	'Disabled': 'off',
	'Searching': 'searching',
	'Requesting power': 'requesting',
	'Delivering power': 'on',
	'Fault': 'fault',
	'Other fault': 'fault',
};

const valid_name = (d) => type(d) == 'string' && match(d, /^[A-Za-z0-9_][A-Za-z0-9._-]{0,14}$/) != null;
const num = (v) => type(v) in ['int', 'double'] && v >= 0 ? v : null;
const tenth = (v) => int(v * 10 + 0.5) / 10.0;

const state_of = (info, device) => STATES[info?.ports?.[device]?.status] ?? 'unknown';

/** The `port` sections of a device. */
function sections_of(cfg, device) {
	return filter(U.sections({ poe: cfg ?? {} }, 'poe', 'port'), (s) => U.opt(s, 'name') == device);
}

/** The config lets the port give power (the daemon's default is off). */
function enabled(cfg, device) {
	return length(filter(sections_of(cfg, device), (s) => U.opt(s, 'enable') == '1')) > 0;
}

/**
 * What the UI shows. `cfg`: /etc/config/poe, `restarting`: devices whose power is cut for a moment.
 * `budget` is left out when the config has none: the daemon then answers a number of its own (31 or 65 W) that
 * says nothing about the power supply. `used` is left out until the controller answered (firmware v0.0).
 */
function view(info, cfg, restarting) {
	const ports = {}, global = U.sections({ poe: cfg ?? {} }, 'poe', 'global')[0];

	for (let d, p in info?.ports ?? {}) {
		const state = state_of(info, d), out = ports[d] = { enabled: enabled(cfg, d), state };

		if (state != 'unknown')
			out.watts = tenth(num(p.consumption) ?? 0);

		if (type(p.mode) == 'string')
			out.standard = p.mode;

		if (d in restarting)
			out.restarting = true;
	}

	if (!length(ports))
		return { available: false };

	const out = { available: true, ports };
	const answered = info.firmware != 'v0.0' || length(filter(values(ports), (p) => p.state != 'unknown')) > 0;

	if (answered && num(info.consumption) != null)
		out.used = tenth(info.consumption);

	if (+(U.opt(global, 'budget') ?? 0) > 0 && num(info.budget) > 0)
		out.budget = tenth(info.budget);

	return out;
}

/** Ops that turn the power of a port on or off for good. */
function enable_ops(cfg, device, on) {
	const out = [];

	for (let s in sections_of(cfg, device))
		if (U.opt(s, 'enable') != (on ? '1' : '0'))
			push(out, { op: 'set', config: 'poe', section: s['.name'], values: { enable: on ? '1' : '0' } });

	return out;
}

/**
 * Why cutting the power of `device` needs a clear yes. `ports`: orbo.ports list, null when it failed.
 *   request-port  the caller's connection comes through it (also behind an access point on it)
 *   uplink-port   the main router is behind it
 *   unchecked     neither is known on any port
 */
function risk(ports, device) {
	const p = filter(ports ?? [], (x) => x.device == device)[0];

	if (p?.is_request_port)
		return 'request-port';

	if (p?.uplink)
		return 'uplink-port';

	return length(filter(ports ?? [], (x) => x.is_request_port || x.uplink)) ? null : 'unchecked';
}

export { RUNNER, DIR, OFF, DUE, valid_name, state_of, enabled, view, enable_ops, risk };
