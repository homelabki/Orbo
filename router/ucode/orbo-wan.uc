// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wan` (#28, docs/api.md). Read-only: uplinks are configured
// through `orbo.wizard stage`, which builds its ops with the generators of 'orbo.wan' (the pure
// module router/lib/orbo/wan.uc) and stages them through the safe-apply engine.
//
//   status    netifd's interface dump + mwan3track's STATUS files + ModemManager (mmcli), when present
//   detect    a DHCP discover (udhcpc with a print-only script) and a PPPoE discovery on one port
//   wwanScan  `iwinfo scan` per radio, merged by SSID
//
// netifd is a separate daemon, so its calls are synchronous. `iwinfo` is served by rpcd itself
// (rpcd-mod-iwinfo): a blocking call from here would wait on itself, so scans are deferred.

'use strict';

import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as W from 'orbo.wan';

const PROBE_SCRIPT = getenv('ORBO_DHCP_PROBE') ?? '/usr/libexec/orbo-dhcp-probe';
const MWAN3TRACK = '/var/run/mwan3track';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (same shape as orbo-apply.uc) ──────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout).
	}
}

function fail(ctx, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false };

		try {
			fn(ctx, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.wan: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			fail(ctx, 'unknown', `${e}`);
		}

		return ctx.done ? null : req.defer();
	};
}

function call_or_null(object, method, args) {
	try {
		return bus().call(object, method, args ?? {});
	}
	catch (e) {
		return null;
	}
}

/** Runs a command and returns its stdout (null when it cannot start). */
function run(cmd) {
	const p = fs.popen(cmd, 'r');

	if (!p)
		return null;

	const out = p.read('all');

	p.close();
	return out;
}

function shell_quote(s) {
	return `'${replace(s, "'", "'\\''")}'`;
}

/* ── status ──────────────────────────────────────────────────────────── */

function snapshot() {
	const c = cursor(), cfg = {};

	for (let config in ['network', 'orbo', 'mwan3'])
		cfg[config] = c.get_all(config);

	return cfg;
}

function modems() {
	if (!fs.access('/usr/bin/mmcli', 'x'))
		return [];

	let list = null;

	try {
		list = json(run('/usr/bin/mmcli -L -J 2>/dev/null') ?? 'null');
	}
	catch (e) {
		return [];
	}

	const out = [];

	for (let path in W.modem_paths(list)) {
		if (!match(path, /^[A-Za-z0-9\/_]+$/))
			continue;

		try {
			const m = W.modem_info(json(run(`/usr/bin/mmcli -m ${shell_quote(path)} -J 2>/dev/null`) ?? 'null'));

			if (m)
				push(out, m);
		}
		catch (e) {
			// skip a modem mmcli cannot describe
		}
	}

	return out;
}

function m_status(ctx) {
	const cfg = snapshot();
	const track = {};

	for (let id in W.UPLINKS) {
		const s = fs.readfile(`${MWAN3TRACK}/${id}/STATUS`);

		if (s != null)
			track[id] = trim(s);
	}

	respond(ctx, W.overview(cfg, call_or_null('network.interface', 'dump'), track, modems()));
}

/* ── detect ──────────────────────────────────────────────────────────── */

function carrier_of(dev) {
	return trim(fs.readfile(`/sys/class/net/${dev}/carrier`) ?? '') == '1';
}

function admin_up(dev) {
	const flags = hex(trim(fs.readfile(`/sys/class/net/${dev}/flags`) ?? '0x0'));

	return type(flags) == 'int' && (flags & 1) == 1;
}

/**
 * Probes `dev` for a DHCP server and a PPPoE access concentrator, both at once, about 7 s at most.
 * udhcpc runs with a script that only prints the lease (`-s orbo-dhcp-probe`), in the foreground
 * (`-f`), quits after a lease (`-q`) or after 3 discovers 2 s apart (`-n -t 3 -T 2`), and does not
 * release (no `-R`): the interface keeps whatever netifd configured, and a DHCP WAN being probed
 * keeps its own lease (the server sees a second request from the same MAC and answers with the
 * same address). `pppoe-discovery` only sends PADI and waits for PADO; it never opens a session.
 */
function probe(dev) {
	const q = shell_quote(dev);
	const dhcp = fs.popen(`udhcpc -f -n -q -t 3 -T 2 -A 1 -i ${q} -s ${shell_quote(PROBE_SCRIPT)} 2>/dev/null`, 'r');
	const pppoe = fs.access('/usr/sbin/pppoe-discovery', 'x')
		? fs.popen(`/usr/sbin/pppoe-discovery -I ${q} -t 3 -a 1 2>&1`, 'r')
		: null;

	const dhcp_out = dhcp?.read('all');
	const pppoe_out = pppoe?.read('all');

	dhcp?.close();
	pppoe?.close();

	return [W.parse_dhcp_probe(dhcp_out), W.parse_pppoe(pppoe_out)];
}

function m_detect(ctx, args) {
	const dev = args.device;

	if (dev == null || dev == '')
		return fail(ctx, 'invalid', 'device required', { device: 'required' });

	if (!W.valid_device(dev))
		return fail(ctx, 'invalid', 'bad device name', { device: 'bad-value' });

	if (!fs.stat(`/sys/class/net/${dev}`))
		return fail(ctx, 'not-found', `device "${dev}" not found`, { device: 'not-found' });

	// A bridge member hands every frame to the bridge before udhcpc's or pppoe-discovery's
	// packet socket sees it, and taking it out of the bridge would cut whatever is plugged in
	// there. Report the link only; the port can be probed once it has the WAN role.
	if (fs.stat(`/sys/class/net/${dev}/brport`))
		return respond(ctx, W.detect_result(dev, carrier_of(dev), null, null));

	// An unconfigured port is administratively down: bring the link up for the probe only.
	const was_down = !admin_up(dev);

	if (was_down) {
		system(['ip', 'link', 'set', 'dev', dev, 'up']);

		for (let i = 0; i < 12 && !carrier_of(dev); i++)
			sleep(250);
	}

	let r = null, err = null;

	try {
		const carrier = carrier_of(dev);
		const found = carrier ? probe(dev) : [null, null];

		r = W.detect_result(dev, carrier, found[0], found[1]);
	}
	catch (e) {
		err = e;
	}

	if (was_down)
		system(['ip', 'link', 'set', 'dev', dev, 'down']);

	if (err)
		die(`${err}`);

	respond(ctx, r);
}

/* ── wwanScan ────────────────────────────────────────────────────────── */

/** Scans todo[i…] one after the other (deferred: iwinfo lives in rpcd), then replies. */
function scan_next(ctx, todo, got, i) {
	if (i >= length(todo))
		return respond(ctx, { results: W.merge_scan(got) });

	let called = false;

	const cb = (rc, data) => {
		if (called)
			return;

		called = true;

		try {
			if (rc == UBUS_STATUS_OK)
				push(got, { radio: todo[i], results: data?.results ?? [] });

			scan_next(ctx, todo, got, i + 1);
		}
		catch (e) {
			fail(ctx, 'unknown', `${e}`);
		}
	};

	let d = null;

	try {
		d = bus().defer('iwinfo', 'scan', { device: todo[i] }, cb);
	}
	catch (e) {
		d = null;
	}

	if (!d && !called) {
		conn = null;
		cb(UBUS_STATUS_CONNECTION_FAILED, null);
	}
}

function m_wwan_scan(ctx, args) {
	const radios = keys(call_or_null('network.wireless', 'status') ?? {});
	const radio = args.radio;

	if (radio != null && radio != '' && !(radio in radios))
		return fail(ctx, 'not-found', `radio "${radio}" not found`, { radio: 'not-found' });

	scan_next(ctx, (radio != null && radio != '') ? [radio] : sort(radios), [], 0);
}

return {
	'orbo.wan': {
		status: { args: {}, call: handler(m_status) },
		detect: { args: { device: '' }, call: handler(m_detect) },
		wwanScan: { args: { radio: '' }, call: handler(m_wwan_scan) },
	},
};
