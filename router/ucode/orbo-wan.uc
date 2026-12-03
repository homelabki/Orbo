// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wan` (#28, docs/api.md). Changes no config: uplinks are configured
// through `orbo.wizard stage`, which builds its ops with the generators of 'orbo.wan' (the pure
// module router/lib/orbo/wan.uc) and stages them through the safe-apply engine.
//
//   status    netifd's interface dump + mwan3track's STATUS files + ModemManager (mmcli), when present
//   detect    a DHCP discover (udhcpc with a print-only script) and a PPPoE discovery on one port
//   wwanScan  `iwinfo scan` per radio, merged by SSID
//   portalCheck, portalOpen, portalClose  captive portal sign-in on the Wi-Fi uplink (#185),
//             runtime state only ('orbo.portal')
//
// netifd is a separate daemon, so its calls are synchronous. `iwinfo` is served by rpcd itself
// (rpcd-mod-iwinfo): a blocking call from here would wait on itself, so scans are deferred.

'use strict';

import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as W from 'orbo.wan';
import * as S from 'orbo.speedtest';
import * as P from 'orbo.portal';
import { tcp_peers, arp_parse } from 'orbo.ports';
import { listen_ports } from 'orbo.safeapply';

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

function load_json(path) {
	try {
		return json(fs.readfile(path) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

/** Speed test results (#61): the RAM history, else the flash copy when persistence is on. */
function speedtests(cfg) {
	const st = S.settings(cfg.orbo?.speedtest);
	const raw = load_json(`${S.DIR}/history.json`) ?? (st.persist ? load_json(st.db) : null);

	return S.check_history(raw);
}

function m_status(ctx) {
	const cfg = snapshot();
	const track = {};

	for (let id in W.UPLINKS) {
		const s = fs.readfile(`${MWAN3TRACK}/${id}/STATUS`);

		if (s != null)
			track[id] = trim(s);
	}

	respond(ctx, W.overview(cfg, call_or_null('network.interface', 'dump'), track, modems(), speedtests(cfg)));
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

/* ── captive portal (#185) ───────────────────────────────────────────── */

const PORTAL_NFT = '/tmp/orbo/portal.nft';
const DNS_MS = 2000;
const HTTP_MS = 3000;

/**
 * A socket that leaves through the Wi-Fi uplink whatever mwan3 decides, like `mwan3 use`: bound to
 * the device and marked with mwan3's "default" mark (all its bits), so the main table's route over
 * that device is used. Null when it cannot be made.
 */
function uplink_socket(S, kind, device, timeout) {
	const mask = hex(cursor().get('mwan3', 'globals', 'mmx_mask') ?? '0x3F00');
	const s = S.create(S.AF_INET, kind);

	if (!s)
		return null;

	const tv = { sec: int(timeout / 1000), usec: (timeout % 1000) * 1000 };

	if (!s.setopt(S.SOL_SOCKET, S.SO_BINDTODEVICE, device) ||
	    !s.setopt(S.SOL_SOCKET, S.SO_MARK, type(mask) == 'int' ? mask : 0x3F00) ||
	    !s.setopt(S.SOL_SOCKET, S.SO_RCVTIMEO, tv) ||
	    !s.setopt(S.SOL_SOCKET, S.SO_SNDTIMEO, tv)) {
		warn(`orbo.wan: portal socket: ${S.error()}\n`);
		s.close();
		return null;
	}

	return s;
}

/** The check host's address according to the hotspot's DNS (two servers at most), or null. */
function portal_resolve(S, up, host) {
	if (P.is_ipv4(host))
		return host;

	for (let server in slice(up.dns, 0, 2)) {
		const id = (clock(true)[1] >> 6) & 0xffff;
		const query = P.dns_query(id, host);
		const s = query ? uplink_socket(S, S.SOCK_DGRAM, up.device, DNS_MS) : null;

		if (!s)
			continue;

		const address = s.connect(server, 53) && s.send(query) ? P.dns_answer(s.recv(1500), id) : null;

		s.close();

		if (address)
			return address;
	}

	return null;
}

/** Response headers of the check request (8 KiB at most), or null without an answer. */
function portal_fetch(S, up, address, u) {
	const s = uplink_socket(S, S.SOCK_STREAM, up.device, HTTP_MS);
	let head = '';

	if (!s)
		return null;

	if (s.connect(address, u.port) && s.send(P.http_request(u))) {
		// Each recv() waits up to HTTP_MS; the deadline stops a server that sends byte by byte.
		const end = clock(true)[0] + 2 * HTTP_MS / 1000;

		while (index(head, '\r\n\r\n') < 0 && length(head) < 8192 && clock(true)[0] < end) {
			const data = s.recv(2048);

			if (!length(data))
				break;

			head += data;
		}
	}

	s.close();
	return length(head) ? head : null;
}

/** Blocks rpcd for a few seconds at worst (like `detect`), and only runs when the user asks. */
function m_portal_check(ctx) {
	const up = P.uplink(call_or_null('network.interface', 'dump'));

	if (!up)
		return respond(ctx, { state: 'not-connected' });

	const url = P.check_url({ orbo: cursor().get_all('orbo') });
	const u = P.parse_url(url);
	let S = null;

	try {
		S = require('socket');
	}
	catch (e) {
		return fail(ctx, 'unknown', 'ucode-mod-socket is not installed');
	}

	const address = portal_resolve(S, up, u.host);

	if (!address)
		return respond(ctx, { state: 'offline', reason: 'dns' });

	respond(ctx, P.classify(portal_fetch(S, up, address, u), url));
}

/** Orbo's uhttpd ports, to find the connection of the device that is calling. */
function ui_ports() {
	const c = cursor();
	const out = [...listen_ports(c.get('uhttpd', 'orbo', 'listen_http')), ...listen_ports(c.get('uhttpd', 'orbo', 'listen_https'))];

	return length(out) ? out : [8888, 8889];
}

function command(cmd) {
	const p = fs.popen(`( ${cmd} ) 2>&1`, 'r');
	const out = p?.read('all');

	return p?.close() == 0 ? null : (trim(out ?? '') || 'failed');
}

function m_portal_open(ctx) {
	const dump = call_or_null('network.interface', 'dump');
	const up = P.uplink(dump);

	if (!up || !length(up.dns))
		return fail(ctx, 'conflict', 'the Wi-Fi uplink is not connected', { wwan: 'not-found' });

	const ports = ui_ports();
	const peers = [...tcp_peers(fs.readfile('/proc/net/tcp'), ports), ...tcp_peers(fs.readfile('/proc/net/tcp6'), ports)];
	const client = P.caller(peers, arp_parse(fs.readfile('/proc/net/arp')), P.neigh6(run('ip -6 neigh show 2>/dev/null')));

	if (!client)
		return fail(ctx, 'not-found', 'the device using Orbo was not found on the local network', { client: 'not-found' });

	fs.mkdir('/tmp/orbo', 0755);
	fs.writefile(PORTAL_NFT, P.nft_ruleset(up.dns[0]));

	const err = command(P.route_command(up)) ?? command(`nft -f ${PORTAL_NFT}`) ?? command(P.client_command(client.mac));

	fs.unlink(PORTAL_NFT);

	if (err) {
		command(P.close_command());
		return fail(ctx, 'unknown', err);
	}

	const r = { client: client.ip, seconds: P.OPEN_SECONDS };
	const router = P.lan_address(dump);

	if (router)
		r.router = router;

	respond(ctx, r);
}

function m_portal_close(ctx) {
	command(P.close_command());
	respond(ctx, { closed: true });
}

return {
	'orbo.wan': {
		status: { args: {}, call: handler(m_status) },
		detect: { args: { device: '' }, call: handler(m_detect) },
		wwanScan: { args: { radio: '' }, call: handler(m_wwan_scan) },
		portalCheck: { args: {}, call: handler(m_portal_check) },
		portalOpen: { args: {}, call: handler(m_portal_open) },
		portalClose: { args: {}, call: handler(m_portal_close) },
	},
};
