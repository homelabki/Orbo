// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wan` (#28, docs/api.md). Changes no config: uplinks are configured
// through `orbo.wizard stage`, which builds its ops with the generators of 'orbo.wan' (the pure
// module router/lib/orbo/wan.uc) and stages them through the safe-apply engine.
//
//   status    netifd's interface dump + mwan3track's STATUS files + ModemManager (mmcli), when present,
//             and the Wi-Fi uplink's link rate (`iwinfo assoclist` / `info` on its station, #292)
//   detect    a DHCP discover (udhcpc with a print-only script) and a PPPoE discovery on one port
//   wwanScan  `iwinfo scan` per radio, merged by SSID
//   wwanInfo  the Wi-Fi uplink now (#286): its radio and band, `iwinfo info` of the station, the radios
//   portalCheck, portalOpen, portalClose  captive portal sign-in on the Wi-Fi uplink (#185),
//             runtime state only ('orbo.portal')
//   portalWatch whether the Wi-Fi uplink fails its health checks and the last automatic sign-in check
//             (#291), as the cron sampler /usr/libexec/orbo-quality saved it in RAM
//   setBridge bridge mode on or off (#232): builds the ops with orbo.wan bridge_ops and stages them
//             through `orbo.apply stage` (never writes UCI itself)
//   setUplink the settings of a wired uplink (#425: VLAN, MAC address, a provider profile), staged the same way
//   quality   latency, jitter and loss of each uplink over 24 h (#254): what the cron sampler
//             /usr/libexec/orbo-quality keeps in RAM ('orbo.quality')
//   qualityLive the live view (#308): the last round of one ping per target, and the next round
//             started in the background (never waited on)
//
// netifd is a separate daemon, so its calls are synchronous. `iwinfo`, `uci` and `orbo.apply` are served
// by rpcd itself: a blocking call from here would wait on itself, so those calls are deferred.

'use strict';

import * as fs from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as W from 'orbo.wan';
import * as U from 'orbo.uciops';
import * as S from 'orbo.speedtest';
import * as P from 'orbo.portal';
import * as D from 'orbo.uplinkdev';
import * as OI from 'orbo.orangeio';	// Orange (#425)
import * as FR from 'orbo.free';	// Free (#425)
import * as Q from 'orbo.quality';
import { big_endian, tcp_peers, arp_parse, board_ports, roles_of, wired_uplink, tv_follow } from 'orbo.ports';
import { listen_ports } from 'orbo.safeapply';
import * as R from 'orbo.rpc';

const PROBE_SCRIPT = getenv('ORBO_DHCP_PROBE') ?? '/usr/libexec/orbo-dhcp-probe';
const MWAN3TRACK = '/var/run/mwan3track';
const BOARD = getenv('ORBO_BOARD_JSON') ?? '/etc/board.json';
const RUN = getenv('ORBO_RUN') ?? '/var/run/orbo';
const ROOT = getenv('ORBO_ROOT') ?? '';
const RELAYD = '/usr/sbin/relayd';
const QUALITY = getenv('ORBO_QUALITY_DIR') ?? '/tmp/orbo/quality';

const respond = R.respond, fail = R.fail;
const guard = R.attempt('orbo.wan'), handler = R.deferred('orbo.wan');
const C = R.caller(connect, 10, guard);
const bus = C.bus, acall = C.acall;

/* ── request plumbing ────────────────────────────────────────────────── */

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

/** netifd's handler of an IPv4 tunnel is installed (#425). */
function has_feature(id) {
	return FR.HANDLER[id] == null || !!fs.access(`${ROOT}${FR.HANDLER[id]}`);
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

/** What orbo-free keeps of Free's line (#425), and whether the package that makes the tunnel is there. */
function free_seen(cfg, id) {
	const o = FR.settings(cfg, id);

	return o ? { ...(load_json(`${RUN}/free-${id}.json`) ?? {}), package: has_feature(FR.feature(o.address)) } : null;
}

function m_status(ctx) {
	const cfg = snapshot();
	const track = {};

	for (let id in W.UPLINKS) {
		const s = fs.readfile(`${MWAN3TRACK}/${id}/STATUS`);

		if (s != null)
			track[id] = trim(s);
	}

	// Orange (#425): what the line answered, kept by the DHCP clients' hooks.
	const replies = {};

	for (let id in ['wan', 'wan2'])
		if (cfg.orbo?.[`provider_${id}`])
			replies[id] = { v4: fs.readfile(`${RUN}/orange-${id}.v4`), v6: fs.readfile(`${RUN}/orange-${id}.v6`), free: free_seen(cfg, id) };

	const ov = W.overview(cfg, call_or_null('network.interface', 'dump'), track, modems(), speedtests(cfg), replies);

	// The Wi-Fi uplink's link rate (#292): iwinfo lives in rpcd, so deferred; any failure leaves it out.
	const w = filter(ov.uplinks, (u) => u.interface == 'wwan' && u.up && u.device)[0];

	if (!w || !W.valid_device(w.device))
		return respond(ctx, ov);

	acall(ctx, 'iwinfo', 'assoclist', { device: w.device }, (rc, assoc) => {
		acall(ctx, 'iwinfo', 'info', { device: w.device }, (rc2, info) => {
			const l = W.link_of(rc == UBUS_STATUS_OK ? assoc : null, rc2 == UBUS_STATUS_OK ? info : null);

			if (l)
				w.link = l;

			respond(ctx, ov);
		});
	});
}

/* ── connection quality (#254) ───────────────────────────────────────── */

function m_quality(ctx) {
	let ring = null;

	try {
		ring = json(fs.readfile(`${QUALITY}/ring.json`) ?? 'null');
	}
	catch (e) {
		// a half-written file: the next minute's is whole (written to .tmp, then renamed)
	}

	respond(ctx, Q.view(Q.settings(cursor().get_all('orbo', 'quality')), ring, time()));
}

/* ── live view (#308) ────────────────────────────────────────────────── */

/**
 * Starts one live round in the background unless one is running (a lock directory, ignored after
 * LIVE_STALE s): one ping per target of each uplink measured, like the sampler's plan. → started.
 */
function live_start(cur, cfg, now) {
	const lock = `${QUALITY}/live.lock`;

	fs.mkdir('/tmp/orbo', 0700);
	fs.mkdir(QUALITY, 0700);

	if (!fs.mkdir(lock, 0700)) {
		const st = fs.stat(lock);

		if (st && now - st.mtime <= Q.LIVE_STALE)
			return false;

		fs.rmdir(lock);

		if (!fs.mkdir(lock, 0700))
			return false;
	}

	const dump = call_or_null('network.interface', 'dump');
	const ov = dump ? W.live_overview(fs, cur, dump) : null;
	const script = ov ? Q.live_script(Q.plan(ov, Q.devices(dump), cfg, cur.get_all('mwan3')), now, `${QUALITY}/live`) : null;

	if (!script) {
		fs.rmdir(lock);
		return false;
	}

	// Detached: the shell returns at once, the round goes on without rpcd.
	run(`( ${script}; rmdir ${lock} ) </dev/null >/dev/null 2>&1 &`);

	return true;
}

function m_quality_live(ctx) {
	const cur = cursor();
	const cfg = Q.settings(cur.get_all('orbo', 'quality'));
	const now = time();

	if (!cfg.enabled)
		return respond(ctx, Q.live_view(cfg, null));

	const last = Q.live_parse(fs.readfile(`${QUALITY}/live`), now);

	live_start(cur, cfg, now);
	respond(ctx, Q.live_view(cfg, last));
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
		C.drop();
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

/* ── wwanInfo (wwan band #286) ──────────────────────────────────────── */

function m_wwan_info(ctx) {
	const wireless = cursor().get_all('wireless') ?? {};
	const wstatus = call_or_null('network.wireless', 'status') ?? {};
	const live = W.wwan_iface(wstatus);
	const ifname = live?.ifname && match(live.ifname, /^[A-Za-z0-9._-]+$/) ? live.ifname : null;
	const mac = ifname ? fs.readfile(`/sys/class/net/${ifname}/address`) : null;

	if (!ifname)
		return respond(ctx, W.wwan_link(wireless, wstatus, null, mac));

	let called = false;
	const cb = (rc, data) => {
		if (called)
			return;

		called = true;

		try {
			respond(ctx, W.wwan_link(wireless, wstatus, rc == UBUS_STATUS_OK ? data : null, mac));
		}
		catch (e) {
			fail(ctx, 'unknown', `${e}`);
		}
	};

	let d = null;

	try {
		d = bus().defer('iwinfo', 'info', { device: ifname }, cb);
	}
	catch (e) {
		d = null;
	}

	if (!d && !called) {
		C.drop();
		cb(UBUS_STATUS_CONNECTION_FAILED, null);
	}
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

/** sign-in check (#291): what the sampler saved. */
function m_portal_watch(ctx) {
	respond(ctx, P.auto_view(load_json(getenv('ORBO_PORTAL_WATCH') ?? '/tmp/orbo/portal-watch.json'), time()));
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

	const ports = ui_ports(), big = big_endian(fs.readfile);
	const peers = [...tcp_peers(fs.readfile('/proc/net/tcp'), ports, big), ...tcp_peers(fs.readfile('/proc/net/tcp6'), ports, big)];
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

/* ── bridge mode (#232) ──────────────────────────────────────────────── */

/** `uci get` of several configs for the caller's session (committed + staged): done({ config: values }). */
function session_configs(ctx, names, done, i, out) {
	i ??= 0;
	out ??= {};

	if (i >= length(names))
		return done(out);

	acall(ctx, 'uci', 'get', { config: names[i], ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', `uci get ${names[i]} denied`);

		out[names[i]] = rc == UBUS_STATUS_OK ? (data?.values ?? {}) : null;
		session_configs(ctx, names, done, i + 1, out);
	});
}

/** The Wi-Fi uplink's address now ({ address, mask }), or null. */
function wwan_address(dump) {
	const live = W.dump_entry(dump, 'wwan');
	const a = live?.up ? live['ipv4-address']?.[0] : null;

	return a?.address ? { address: a.address, mask: a.mask ?? 32 } : null;
}

function read_board() {
	try {
		return json(fs.readfile(BOARD) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function m_set_bridge(ctx, args) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	session_configs(ctx, ['network', 'dhcp', 'firewall', 'wireless', 'mwan3', 'orbo', 'system'], (cfg) => {
		const ports = board_ports(read_board());
		const wwan = wwan_address(call_or_null('network.interface', 'dump'));
		const facts = {
			relayd: !!fs.access(RELAYD, 'x'),
			wired: wired_uplink(ports, cfg.network, roles_of(ports, cfg.network)),
			wwan,
		};
		const bad = W.bridge_errors(cfg, args, facts);

		if (bad)
			return fail(ctx, 'invalid', 'bridge mode cannot be changed, nothing was staged', bad);

		const on = args.enabled;
		const fallback = args.fallback != null ? { address: args.fallback.address, mask: args.fallback.mask } : W.bridge_fallback(wwan);
		const b = W.builder(cfg);

		W.bridge_ops(b, on, { fallback });

		const ops = b.ops();
		const routed = W.bridge_routed_lan(cfg) ?? U.iface_cidr(cfg.network?.lan);
		const info = {
			hostname: U.sections(cfg, 'system', 'system')[0]?.hostname ?? 'OpenWrt',
			port: ui_ports()[0],
			fallback: on ? fallback.address : (routed?.address ?? '192.168.1.1'),
		};

		if (on && wwan)
			info.address = wwan.address;

		const method = length(ops) ? 'stage' : 'status';
		const a = length(ops) ? { ops, label: W.BRIDGE_LABEL[on ? 'on' : 'off'] } : {};

		acall(ctx, 'orbo.apply', method, { ...a, ubus_rpc_session: ctx.sid }, (rc, data) => {
			if (rc == UBUS_STATUS_OK)
				return respond(ctx, { status: data, ...info });

			if (data?.error)
				return respond(ctx, data, rc);

			fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
		});
	});
}

/* ── one uplink (#425) ───────────────────────────────────────────────── */

const UPLINK_LABEL = 'Internet connection';

/** `orbo.apply` for the caller's session; its answer (or error) goes to done or back to the caller. */
function apply_call(ctx, method, args, done) {
	acall(ctx, 'orbo.apply', method, { ...args, ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_OK)
			return done(data);

		if (data?.error)
			return respond(ctx, data, rc);

		fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
	});
}

function m_set_uplink(ctx, args) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	const u = args.uplink;

	if (type(u) != 'object')
		return fail(ctx, 'invalid', 'uplink required', { uplink: 'required' });

	if (!(u.interface in ['wan', 'wan2']))
		return fail(ctx, 'invalid', 'uplink must be wan or wan2', { interface: 'bad-value' });

	session_configs(ctx, ['network', 'firewall', 'orbo', 'sqm', 'dhcp', 'mwan3'], (cfg) => {
		const s = cfg.network?.[u.interface];

		if (s == null)
			return fail(ctx, 'not-found', `no uplink ${u.interface}`, { interface: 'not-found' });

		const known = map(modems(), (m) => m.device);

		// A modem that is unplugged now can still be edited.
		if (s.proto == 'modemmanager')
			push(known, s.device);

		const bad = {};

		if (u.name != null && (type(u.name) != 'string' || length(u.name) > 64 || match(u.name, /[\r\n]/)))
			bad.name = 'too-long';

		for (let x in W.uplink_errors(u, { cfg, modems: known, egress: () => OI.egress_ok(fs), has: has_feature }))
			bad[x[0]] ??= x[1];

		// A VLAN needs a port: an uplink that was a modem has none.
		const base = s.proto == 'modemmanager' ? null : D.split_device(s.device)?.base;

		if (u.proto != 'modem' && base == null)
			bad.proto ??= 'no-port';

		if (length(bad))
			return fail(ctx, 'invalid', 'invalid uplink settings, nothing was staged', bad);

		const b = W.builder(cfg);

		W.uplink_ops(b, OI.prepare(fs, u), base);
		tv_follow(b, board_ports(read_board()));

		const ops = b.ops();

		if (!length(ops))
			return apply_call(ctx, 'status', {}, (st) => respond(ctx, st));

		apply_call(ctx, 'stage', { ops, label: length(args.label ?? '') ? args.label : UPLINK_LABEL }, (st) => respond(ctx, st));
	});
}

return {
	'orbo.wan': {
		status: { args: {}, call: handler(m_status) },
		detect: { args: { device: '' }, call: handler(m_detect) },
		wwanScan: { args: { radio: '' }, call: handler(m_wwan_scan) },
		wwanInfo: { args: {}, call: handler(m_wwan_info) },
		portalCheck: { args: {}, call: handler(m_portal_check) },
		portalWatch: { args: {}, call: handler(m_portal_watch) }, // sign-in check (#291)
		portalOpen: { args: {}, call: handler(m_portal_open) },
		portalClose: { args: {}, call: handler(m_portal_close) },
		setBridge: { args: { enabled: false, fallback: {} }, call: handler(m_set_bridge) },
		setUplink: { args: { uplink: {}, label: '' }, call: handler(m_set_uplink) }, // #425
		quality: { args: {}, call: handler(m_quality) },
		qualityLive: { args: {}, call: handler(m_quality_live) }, // live view (#308)
	},
};
