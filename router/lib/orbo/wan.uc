// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the uplinks (rpcd plugin router/ucode/orbo-wan.uc, #28): the `status` overview from
// netifd and mwan3track, the `detect` probe output, the merged `wwanScan` list, and the generators
// that turn a `WizardInternet` (ui/src/api/types.ts) into `orbo.apply` change ops for `network`,
// `wireless`, `firewall`, `mwan3` and `orbo`. The wizard plugin (#35) calls the generators; they
// stage nothing themselves.
// No I/O and no native modules (router/tests/unit runs it with a plain ucode).
// Installed as /usr/share/ucode/orbo/wan.uc, imported as 'orbo.wan'.

'use strict';

import * as U from 'orbo.uciops';
import * as D from 'orbo.uplinkdev';	// VLAN and MAC address (#425)
import * as E from 'orbo.profile';	// provider profiles (#425)
import * as V from 'orbo.providers';
import * as F from 'orbo.free';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function`.

const UPLINKS = ['wan', 'wan2', 'wwan'];

/** Routing metric of each uplink in the main table (mwan3 needs distinct metrics). */
const METRIC = { wan: '10', wan2: '20', wwan: '30' };

/** Ping targets when a single uplink gets an mwan3 interface for the first time. */
const TRACK_DEFAULT = ['1.1.1.1', '9.9.9.9'];

/** mwan3 policy names: `WizardDual.policy` → section. `single` holds the one uplink otherwise. */
const POLICY = { failover: 'failover', balance: 'balanced' };
const POLICY_SINGLE = 'single';

/** mwan3 rules of the stock config that send traffic to a policy. Orbo points them all at its own. */
const RULES = ['default_rule_v4', 'default_rule_v6', 'https'];

const DEVICE = /^[A-Za-z0-9][A-Za-z0-9._@-]{0,14}$/;

/* ── small helpers ───────────────────────────────────────────────────── */

const opt = U.opt, list = U.list, sections = U.sections;

/** "a.b.c.d" → prefix length (255.255.255.0 → 24), null when not a contiguous mask. */
function mask_bits(dotted) {
	const p = split(dotted ?? '', '.');

	if (length(p) != 4)
		return null;

	let bits = 0, ended = false;

	for (let x in p) {
		let n = +x;

		if (type(n) != 'int' || n < 0 || n > 255)
			return null;

		for (let i = 7; i >= 0; i--) {
			if (n & (1 << i)) {
				if (ended)
					return null;

				bits++;
			}
			else
				ended = true;
		}
	}

	return bits;
}

function valid_device(d) {
	return type(d) == 'string' && match(d, DEVICE) != null && index(d, '..') < 0;
}

/* ── status (`orbo.wan status`) ──────────────────────────────────────── */

/** UCI `proto` → `UplinkProto`. */
function proto_of(p) {
	if (p == 'pppoe' || p == 'static' || p == 'dhcp')
		return p;

	if (p in ['modemmanager', 'qmi', 'mbim', 'ncm', '3g', 'wwan'])
		return 'modem';

	return 'dhcp';
}

/** Interface of `dump` (netifd `network.interface dump`) by name. */
function dump_entry(dump, name) {
	for (let i in dump?.interface ?? [])
		if (i?.interface == name)
			return i;

	return null;
}

/** Stock `policy` name → `WanOverview.policy`; other policies by their member metrics. */
function mwan3_policy(cfg) {
	const name = opt(cfg?.mwan3?.default_rule_v4, 'use_policy');

	if (name == null || name == POLICY_SINGLE)
		return null;

	if (name == 'failover')
		return 'failover';

	if (name == 'balanced')
		return 'balance';

	const metrics = {};
	let n = 0;

	for (let m in list(cfg?.mwan3?.[name], 'use_member')) {
		const s = cfg?.mwan3?.[m];

		if (s == null)
			continue;

		metrics[opt(s, 'metric') ?? '1'] = true;
		n++;
	}

	if (n < 2)
		return null;

	return length(keys(metrics)) > 1 ? 'failover' : 'balance';
}

/**
 * mwan3 state of each uplink, from the mwan3track STATUS files (`track`: interface → file content,
 * absent when mwan3track does not run for it) and netifd's `up`. An online member that the default
 * policy does not use right now (a lower metric is online) is `standby`.
 */
function mwan3_states(cfg, track, up) {
	const out = {};
	// #282: bridge mode (#232, `network.relay`, see is_bridge) turns mwan3 off on wwan, the router's
	// only way out: netifd says whether it is online.
	const relay = cfg?.network?.relay;
	const bridged = relay?.['.type'] == 'interface' && opt(relay, 'proto') == 'relay' && opt(relay, 'disabled') != '1';

	for (let id in UPLINKS) {
		const s = cfg?.mwan3?.[id];

		if (s == null || s['.type'] != 'interface')
			continue;

		const raw = track?.[id];
		let st;

		if (bridged && id == 'wwan')
			st = up?.[id] ? 'online' : 'offline';
		else if (opt(s, 'enabled') != '1')
			st = 'disabled';
		else if (raw == 'online' || raw == 'disconnecting')
			st = 'online';
		else if (raw == 'offline' || raw == 'connecting')
			st = 'offline';
		else if (raw == 'disabled')
			st = 'disabled';
		else
			st = up?.[id] ? 'online' : 'offline';

		if (st == 'online' && !up?.[id])
			st = 'offline';

		out[id] = st;
	}

	const policy = opt(cfg?.mwan3?.default_rule_v4, 'use_policy');
	const metric = {};
	let best = null;

	for (let m in list(cfg?.mwan3?.[policy], 'use_member')) {
		const s = cfg?.mwan3?.[m], id = opt(s, 'interface');

		if (!(id in UPLINKS))
			continue;

		const v = +(opt(s, 'metric') ?? '1');

		metric[id] = metric[id] != null ? min(metric[id], v) : v;

		if (out[id] == 'online')
			best = best != null ? min(best, v) : v;
	}

	for (let id, v in metric)
		if (out[id] == 'online' && best != null && v > best)
			out[id] = 'standby';

	return out;
}

/**
 * `WanStatus.speed` of each uplink: its newest speed test (`SpeedtestResult` list, any order), in
 * bit/s. An uplink never tested has none (#199).
 */
function speeds_of(results) {
	const out = {}, at = {};

	for (let r in (type(results) == 'array' ? results : [])) {
		if (type(r) != 'object' || !(r.iface in UPLINKS) || type(r.ts) != 'int' ||
		    type(r.down_bps) != 'int' || type(r.up_bps) != 'int')
			continue;

		if (at[r.iface] == null || r.ts > at[r.iface]) {
			at[r.iface] = r.ts;
			out[r.iface] = { down: r.down_bps, up: r.up_bps };
		}
	}

	return out;
}

/* ── Wi-Fi uplink link rate (#292) ───────────────────────────────────── */

/** iwinfo rates are kbit/s: a positive one in bit/s, else null. */
function kbit(v) {
	return type(v) == 'int' && v > 0 ? v * 1000 : (type(v) == 'double' && v > 0 ? int(v * 1000) : null);
}

/**
 * `WanStatus.link` of the Wi-Fi uplink from rpcd `iwinfo assoclist` and `iwinfo info` on its station
 * interface (e.g. phy1-sta0), either may be null: the rate the access point sends at (`down`, the
 * station's rx rate) and the one the router sends at (`up`, tx), in bit/s, with the signal (dBm) and the
 * band. On a station the assoclist holds the access point (the entry of `info.bssid` when there are
 * several). Without assoclist rates, `info.bitrate` (the tx rate) gives `up`. Null when no rate is known.
 */
function link_of(assoc, info) {
	const list = type(assoc?.results) == 'array' ? filter(assoc.results, (r) => type(r) == 'object') : [];
	const bssid = lc(info?.bssid ?? '');
	const ap = filter(list, (r) => lc(r.mac ?? '') == bssid)[0] ?? list[0];
	const l = {};
	const down = kbit(ap?.rx?.rate), up = kbit(ap?.tx?.rate) ?? kbit(info?.bitrate);

	if (down)
		l.down = down;

	if (up)
		l.up = up;

	if (!length(l))
		return null;

	const sig = ap?.signal ?? info?.signal;

	if (type(sig) == 'int' && sig < 0)
		l.signal = sig;

	const f = info?.frequency;

	if (type(f) == 'int' && f > 0)
		l.band = f < 3000 ? '2g' : (f < 5925 ? '5g' : '6g');

	return l;
}

/** `WanStatus` of uplink `id`, or null when it is not configured (no section, or `disabled 1`). */
function uplink_status(cfg, dump, id, mwan3, speeds, replies) {
	const s = cfg?.network?.[id];

	if (s == null || s['.type'] != 'interface' || U.is_off(s))
		return null;

	const live = dump_entry(dump, id);
	const st = { interface: id, proto: proto_of(opt(s, 'proto')), up: !!live?.up, dns: [] };
	const name = opt(cfg?.orbo?.[id], 'name');

	if (name)
		st.name = name;

	let device = id == 'wwan' ? (live?.device ?? live?.l3_device) : opt(s, 'device');

	if (device) {
		st.device = device;

		if (id != 'wwan') {
			const port = split(device, '.')[0];

			st.port = opt(cfg?.orbo?.[`port_${replace(port, /[^A-Za-z0-9_]/g, '_')}`], 'label') ?? port;
		}
	}

	if (live?.up) {
		if (live.uptime != null)
			st.uptime = live.uptime;

		const a = live['ipv4-address']?.[0];

		if (a?.address) {
			st.ipv4 = { address: a.address, mask: a.mask ?? 32 };

			for (let r in live.route ?? [])
				if (r?.target == '0.0.0.0' && r?.mask == 0 && r?.nexthop && r.nexthop != '0.0.0.0') {
					st.ipv4.gateway = r.nexthop;
					break;
				}

			if (st.ipv4.gateway == null && a.ptpaddress && a.ptpaddress != '0.0.0.0')
				st.ipv4.gateway = a.ptpaddress;
		}

		st.dns = [...(live['dns-server'] ?? [])];
	}

	// The delegated prefix sits on the DHCPv6 sibling (`wan6`, or netifd's alias `wan_6`).
	for (let n in [id, `${id}6`, `${id}_6`]) {
		const p = dump_entry(dump, n)?.['ipv6-prefix']?.[0];

		if (dump_entry(dump, n)?.up && p?.address) {
			st.ipv6_prefix = { address: p.address, mask: p.mask };
			break;
		}
	}

	// Provider profile (#425), and the line's answer when it is a refusal.
	const provider = id != 'wwan' ? V.current(cfg, id) : null;

	if (provider) {
		const refused = V.PROFILES[provider].refusal?.(st.ipv4?.address, replies?.[id]);

		st.provider = provider;

		if (refused)
			st.refused = refused;

		// Free: IPv4 is a tunnel, the line itself (its DNS servers too) is the DHCPv6 sibling.
		if (V.PROFILES[provider].tunnel && replies) {
			const six = dump_entry(dump, `${id}6`);

			st.tunnel = F.status(cfg, id, live, six, replies[id]?.free);

			if (six?.up && !length(st.dns))
				st.dns = [...(six['dns-server'] ?? [])];
		}
	}

	if (mwan3?.[id])
		st.mwan3 = mwan3[id];

	if (speeds?.[id])
		st.speed = { ...speeds[id] };

	return st;
}

/**
 * `WanOverview` from a UCI snapshot, netifd's dump, mwan3track states, the detected modems and the
 * speed test results (`speeds_of`). `replies`: what an Orange line answered ({ wan: { v4, v6 } }, hex, #425), and
 * what is known of Free's tunnel ({ wan: { free } }, orbo.free status).
 */
function overview(cfg, dump, track, modems, results, replies) {
	const speeds = speeds_of(results);
	const up = {};

	for (let id in UPLINKS)
		up[id] = !!dump_entry(dump, id)?.up;

	const states = mwan3_states(cfg, track, up);
	const uplinks = [];

	for (let id in UPLINKS) {
		const st = uplink_status(cfg, dump, id, states, speeds, replies);

		if (st)
			push(uplinks, st);
	}

	const r = { uplinks, modems: modems ?? [] };
	const policy = mwan3_policy(cfg);

	if (policy)
		r.policy = policy;

	return r;
}

/** mwan3track's state files: `<dir>/<interface>/STATUS`. */
const MWAN3TRACK = '/var/run/mwan3track';

/**
 * `overview` without modems or speed tests, for the event recorder (#217): which uplink is in use
 * right now. I/O comes in: `fs` (the fs module), `cur` (a uci cursor) and `dump` (netifd's
 * `network.interface dump`). Null when the config cannot be read.
 */
function live_overview(fs, cur, dump) {
	const cfg = {};

	for (let config in ['network', 'orbo', 'mwan3'])
		cfg[config] = cur?.get_all(config);

	if (cfg.network == null)
		return null;

	const track = {};

	for (let id in UPLINKS) {
		const s = fs?.readfile(`${MWAN3TRACK}/${id}/STATUS`);

		if (s != null)
			track[id] = trim(s);
	}

	return overview(cfg, dump, track, [], []);
}

/* ── modems (ModemManager's mmcli -J) ────────────────────────────────── */

/** Modem paths from `mmcli -L -J`. */
function modem_paths(j) {
	return filter(j?.['modem-list'] ?? [], (p) => type(p) == 'string' && length(p));
}

/** `ModemInfo` from `mmcli -m <path> -J`, null when unusable. */
function modem_info(j) {
	const g = j?.modem?.generic;
	const device = g?.device;

	if (type(device) != 'string' || !length(device))
		return null;

	const m = { device };
	const model = join(' ', filter([g.manufacturer, g.model], (x) => type(x) == 'string' && length(x) && x != '--'));

	if (length(model))
		m.model = model;

	if (g['unlock-required'] == 'sim-pin')
		m.pin_required = true;

	return m;
}

/* ── detect (`orbo.wan detect`) ──────────────────────────────────────── */

/**
 * Lease from the output of the udhcpc probe script (router/libexec/orbo-dhcp-probe: one JSON object
 * per event). Null when no `bound` event came.
 */
function parse_dhcp_probe(text) {
	let lease = null;

	for (let line in split(text ?? '', '\n')) {
		if (!length(trim(line)))
			continue;

		let e = null;

		try {
			e = json(line);
		}
		catch (err) {
			continue;
		}

		if (type(e) != 'object' || !(e.event in ['bound', 'renew']) || !e.ip)
			continue;

		let mask = e.mask != null && length(`${e.mask}`) ? +e.mask : mask_bits(e.subnet);

		if (type(mask) != 'int' || mask < 0 || mask > 32)
			mask = 32;

		lease = { address: e.ip, mask, dns: filter(split(e.dns ?? '', /[ \t]+/), (x) => length(x)) };

		const gw = filter(split(e.router ?? '', /[ \t]+/), (x) => length(x))[0];

		if (gw)
			lease.gateway = gw;
	}

	return lease;
}

/** PADO from `pppoe-discovery` output: { ac? } when an access concentrator answered, else null. */
function parse_pppoe(text) {
	let found = null;

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^Access-Concentrator:[ \t]*(.*)$/);

		if (m) {
			found = {};

			if (length(trim(m[1])))
				found.ac = trim(m[1]);

			break;
		}

		if (match(line, /^AC-Ethernet-Address:/))
			found ??= {};
	}

	return found;
}

/** `WanDetect`. */
function detect_result(device, carrier, dhcp, pppoe) {
	const r = { device, carrier: !!carrier };

	if (dhcp)
		r.dhcp = dhcp;

	if (pppoe)
		r.pppoe = pppoe;

	if (dhcp)
		r.suggested = 'dhcp';
	else if (pppoe)
		r.suggested = 'pppoe';

	return r;
}

/* ── wwanScan (`orbo.wan wwanScan`) ──────────────────────────────────── */

function band_of(res) {
	if (res?.band in [2, '2', '2g'])
		return '2g';

	if (res?.band in [5, '5', '5g'])
		return '5g';

	if (res?.band in [6, '6', '6g'])
		return '6g';

	const mhz = +(res?.mhz ?? 0);

	if (mhz > 0)
		return mhz < 3000 ? '2g' : mhz < 5950 ? '5g' : '6g';

	const ch = +(res?.channel ?? 0);

	return ch > 14 ? '5g' : '2g';
}

/** rpcd-mod-iwinfo `encryption` object → `WwanScanResult.encryption`. */
function encryption_of(enc) {
	if (type(enc) != 'object' || !enc.enabled)
		return 'none';

	const auth = enc.authentication ?? [];
	const wpa = enc.wpa ?? [];

	if (length(enc.wep ?? []) && !length(wpa))
		return 'wep';

	if ('802.1x' in auth)
		return (3 in wpa) ? 'wpa3-eap' : 'wpa2-eap';

	if ('sae' in auth)
		return ('psk' in auth) ? 'sae-mixed' : 'sae';

	return 'psk2';
}

function quality_of(res) {
	const q = +(res?.quality ?? 0), qmax = +(res?.quality_max ?? 0);

	if (qmax > 0)
		return min(100, max(0, int(q * 100.0 / qmax + 0.5)));

	const sig = +(res?.signal ?? -100);

	return min(100, max(0, 2 * (sig + 100)));
}

const BAND_ORDER = ['2g', '5g', '6g'];

/**
 * `WwanScanResult[]` from per-radio `iwinfo scan` results ([{ radio, results }]): one row per SSID
 * (hidden networks: one per BSSID), strongest first, with every band the SSID was heard on.
 */
function merge_scan(per_radio) {
	const by = {}, order = [];

	for (let r in per_radio ?? []) {
		for (let res in r?.results ?? []) {
			if (type(res?.bssid) != 'string')
				continue;

			const ssid = type(res.ssid) == 'string' && length(res.ssid) ? res.ssid : null;
			const key = ssid != null ? `s:${ssid}` : `b:${lc(res.bssid)}`;
			const signal = +(res.signal ?? -100);
			const band = band_of(res);
			let row = by[key];

			if (row == null) {
				row = by[key] = { bands: {}, seen: {}, signal: -1000 };
				push(order, key);
			}

			row.bands[band] = true;

			// wwan band (#286): the strongest BSSID per band, so the user can pick the band (radio) to join on.
			const seen = row.seen[band];

			if (seen == null || signal > seen.signal)
				row.seen[band] = {
					band,
					radio: r.radio,
					bssid: uc(res.bssid),
					channel: +(res.channel ?? 0),
					signal,
					quality: quality_of(res),
				};

			if (signal > row.signal) {
				row.signal = signal;
				row.best = {
					bssid: uc(res.bssid),
					channel: +(res.channel ?? 0),
					quality: quality_of(res),
					encryption: encryption_of(res.encryption),
					radio: r.radio,
				};

				if (ssid != null)
					row.best.ssid = ssid;
			}
		}
	}

	const out = [];

	for (let k in order) {
		const row = by[k], b = row.best, res = {};

		if (b.ssid != null)
			res.ssid = b.ssid;

		res.bssid = b.bssid;
		res.bands = filter(BAND_ORDER, (x) => row.bands[x]);
		res.channel = b.channel;
		res.signal = row.signal;
		res.quality = b.quality;
		res.encryption = b.encryption;
		res.radio = b.radio;
		res.seen = map(filter(BAND_ORDER, (x) => row.seen[x]), (x) => row.seen[x]);
		push(out, res);
	}

	return sort(out, (a, b) => b.signal - a.signal);
}

/* ── wwanInfo (`orbo.wan wwanInfo`, wwan band #286) ───────────────────── */

const MAC = /^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$/;

/** The netifd interface name of the `wwan` station in `network.wireless status`, with its radio, or null. */
function wwan_iface(wstatus) {
	for (let radio, r in (type(wstatus) == 'object' ? wstatus : {}))
		for (let i in r?.interfaces ?? [])
			if (i?.section == 'wwan')
				return { radio, ifname: type(i.ifname) == 'string' ? i.ifname : null };

	return null;
}

/**
 * `WwanLink`: the Wi-Fi uplink now. `wireless`: the wireless config (sections by name), `wstatus`:
 * `network.wireless status`, `info`: rpcd `iwinfo info` of the station (or null), `mac`: its address
 * (or null). Radios come with their band, a fixed channel and the access points they serve, because the
 * station sets the channel of its radio: those access points follow the upstream network's channel.
 */
function wwan_link(wireless, wstatus, info, mac) {
	const w = wireless?.wwan;
	const st = type(wstatus) == 'object' ? wstatus : {};
	const out = { connected: false, radios: [] };

	for (let s in sections({ wireless }, 'wireless', 'wifi-device')) {
		const name = s['.name'];
		const band = opt(s, 'band') ?? st[name]?.config?.band;

		if (!(band in BAND_ORDER))
			continue;

		const r = { radio: name, band, ap: [] };
		const ch = +(opt(s, 'channel') ?? 0);

		if (ch > 0)
			r.channel = ch;

		for (let i in sections({ wireless }, 'wireless', 'wifi-iface'))
			if (opt(i, 'device') == name && opt(i, 'mode') == 'ap' && opt(i, 'disabled') != '1' && type(opt(i, 'ssid')) == 'string')
				push(r.ap, opt(i, 'ssid'));

		push(out.radios, r);
	}

	if (type(w) != 'object' || opt(w, 'mode') != 'sta')
		return out;

	out.radio = opt(w, 'device');

	for (let r in out.radios)
		if (r.radio == out.radio)
			out.band = r.band;

	const bssid = type(info?.bssid) == 'string' ? uc(info.bssid) : null;
	const live = wwan_iface(st);

	if (live?.radio == out.radio && bssid && match(bssid, MAC) && bssid != '00:00:00:00:00:00' && +(info.signal ?? 0) < 0) {
		out.connected = true;
		out.bssid = bssid;

		if (type(info.ssid) == 'string' && length(info.ssid))
			out.ssid = info.ssid;

		if (+(info.channel ?? 0) > 0)
			out.channel = +info.channel;

		out.signal = +info.signal;
		out.quality = quality_of(info);
	}

	if (type(mac) == 'string' && match(trim(mac), MAC))
		out.macaddr = uc(trim(mac));

	return out;
}

/* ── change ops ──────────────────────────────────────────────────────── */

/** The op builder shared with the wizard (`orbo.uciops`). */
const builder = U.builder;

/** Zone section (by its `name` option) as the change set leaves it. */
function zone_named(b, name) {
	for (let s in sections(b.cfg, 'firewall', 'zone'))
		if (opt(s, 'name') == name && b.has('firewall', s['.name']))
			return b.section('firewall', s['.name']);

	if (name == 'wwan' && b.has('firewall', 'orbo_wwan'))
		return b.section('firewall', 'orbo_wwan');

	return null;
}

/** Adds (or takes away) network `net` in the firewall zone named `wan`. */
function wan_zone_net(b, net, on) {
	const zone = zone_named(b, 'wan');
	const nets = zone ? list(b.now('firewall', zone['.name']), 'network') : [];

	if (zone && (net in nets) != on)
		b.set('firewall', zone['.name'], { network: on ? [...nets, net] : filter(nets, (n) => n != net) });
}

/**
 * Free (#425): lets the tunnel's packets (IPv4 in IPv6, protocol 4) of uplink `id` in. Without it only answers to
 * what the router sent lately come through. What is inside goes through the firewall as usual.
 */
function tunnel_rule(b, id, on) {
	const name = `orbo_tunnel_${id}`;

	if (on)
		b.ensure('firewall', 'rule', name, {
			name: 'Allow-Orbo-IPv4-Tunnel', src: opt(zone_named(b, 'wan'), 'name') ?? 'wan', family: 'ipv6', proto: '4', target: 'ACCEPT',
		});
	else
		b.remove('firewall', name);
}

/** Field errors [[field, code]] of one `WizardUplink`. `ctx`: { cfg, modems, egress(), has(feature) } */
function uplink_errors(u, ctx) {
	const out = [];
	const e = (field, code) => push(out, [field, code]);
	const is_int = (v, lo, hi) => type(v) == 'int' && v >= lo && v <= hi;
	const text = (v) => type(v) == 'string' && length(v) > 0;

	if (u.proto == 'pppoe') {
		if (!text(u.pppoe?.username))
			e('pppoe.username', 'required');

		if (!text(u.pppoe?.password))
			e('pppoe.password', 'required');

		if (u.pppoe?.vlan != null && !is_int(u.pppoe.vlan, 1, 4094))
			e('pppoe.vlan', 'out-of-range');
	}
	else if (u.proto == 'static') {
		const st = u.static;

		if (!U.is_ipv4(st?.address))
			e('static.address', 'bad-value');

		if (!is_int(st?.mask, 1, 32))
			e('static.mask', 'out-of-range');

		if (!U.is_ipv4(st?.gateway))
			e('static.gateway', 'bad-value');

		const dns = type(st?.dns) == 'array' ? st.dns : [];

		for (let j = 0; j < length(dns); j++)
			if (!U.is_ipv4(dns[j]))
				e(`static.dns.${j}`, 'bad-value');
	}
	else if (u.proto == 'modem') {
		if (!(u.modem?.device in (ctx?.modems ?? [])))
			e('proto', 'no-modem');
		else if (!text(u.modem?.apn))
			e('modem.apn', 'required');
	}
	else if (u.proto != 'dhcp')
		e('proto', 'bad-value');
	else if (V.wanted(u)) {
		// Provider profile (#425)
		const name = V.wanted(u), p = V.PROFILES[name];

		push(out, ...p.errors(u[name], ctx?.cfg, u.interface, D.valid_mac));

		// An older switch (swconfig) would need the VLAN on its own ports too.
		const old_switch = p.vlan != null &&
			length(filter(values(ctx?.cfg?.network ?? {}), (s) => s?.['.type'] == 'switch_vlan'));

		if (old_switch || (p.priority && ctx?.egress && !ctx.egress()))
			e('proto', 'not-supported');

		// Not once it is applied: the package comes from the Internet, which the change may take away.
		if (p.feature && ctx?.has && !ctx.has(p.feature(u[name])))
			e(`${name}.package`, 'not-installed');
	}
	else {
		if (u.vlan != null && !is_int(u.vlan, 1, 4094))
			e('vlan', 'out-of-range');

		if (u.macaddr != null && !D.valid_mac(u.macaddr))
			e('macaddr', 'bad-value');
	}

	return out;
}

/**
 * `network.<wan|wan2>` for one wired (or 4G) uplink (`WizardUplink`). `port` is the device of the
 * port with that role (from the port roles), null to keep the configured one. DHCP takes an optional VLAN
 * and MAC address, or a provider profile (#425; `u.orange.auth`: the new authentication value, made by the
 * plugin when there is a new password).
 */
function uplink_ops(b, u, port) {
	const id = u.interface;
	const provider = V.wanted(u), profile = V.PROFILES[provider ?? ''];

	if (!provider && E.leave_ops(b, id))
		wan_zone_net(b, `${id}6`, false);

	const old = opt(b.now('network', id), 'device');
	const line = provider ? profile.options(b.cfg, id, u[provider]) : null;
	const vlan = provider ? profile.vlan : u.proto == 'dhcp' ? u.vlan : u.proto == 'pppoe' ? u.pppoe?.vlan : null;
	const mac = (provider ? u[provider].macaddr : u.proto == 'dhcp' ? u.macaddr : null) || null;

	// Only the VLAN or MAC address changes: on the port the uplink is on.
	if (port == null && (vlan != null || mac != null))
		port = D.split_device(old)?.base;

	const device = port ? (vlan != null ? `${port}.${vlan}` : port) : null;
	const values = {
		proto: line ? E.v4_proto(line) : u.proto == 'modem' ? 'modemmanager' : u.proto,
		metric: METRIC[id],
		username: '', password: '', ipaddr: '', netmask: '', gateway: '', dns: [],
		apn: '', pincode: '',
		disabled: profile?.tunnel ? '1' : '',
		orbo_tunnel: profile?.tunnel ? '1' : '',
	};

	if (u.proto == 'pppoe') {
		values.username = u.pppoe?.username ?? '';
		values.password = u.pppoe?.password ?? '';
	}
	else if (u.proto == 'static') {
		values.ipaddr = `${u.static.address}/${u.static.mask}`;
		values.gateway = u.static.gateway;
		values.dns = [...(u.static.dns ?? [])];
	}
	else if (u.proto == 'modem') {
		values.device = u.modem?.device ?? '';
		values.apn = u.modem?.apn ?? '';
		values.pincode = u.modem?.pin ?? '';
		values.username = u.modem?.username ?? '';
		values.password = u.modem?.password ?? '';
	}

	if (u.proto != 'modem' && device)
		values.device = device;

	b.ensure('network', 'interface', id, values);

	const at = port ?? D.split_device(old)?.base;

	if (at)
		D.device_ops(b, id, at, { vlan, macaddr: mac != null ? lc(mac) : null, egress: profile?.priority ? profile.priority.egress ?? E.EGRESS : null, igmpversion: profile?.igmpversion });

	// What sat on the uplink's device follows it: DHCPv6 and the smart queue.
	if (u.proto != 'modem' && device && old && device != old) {
		if (opt(b.now('network', `${id}6`), 'device') == old)
			b.set('network', `${id}6`, { device });

		for (let q in b.sections('sqm', 'queue'))
			if (opt(q, 'interface') == old)
				b.set('sqm', q['.name'], { interface: device });
	}

	if (provider && E.apply_ops(b, id, provider, device, line)) {
		wan_zone_net(b, `${id}6`, true);

		if (id != 'wan')
			b.set('network', `${id}6`, { metric: METRIC[id] });
	}

	tunnel_rule(b, id, profile?.tunnel);

	if (u.name)
		b.ensure('orbo', 'uplink', id, { name: u.name });
	else if (b.has('orbo', id))
		b.set('orbo', id, { name: '' });

	// The second wired uplink shares the stock `wan` zone (masquerade, input REJECT).
	if (id == 'wan2') {
		const zone = zone_named(b, 'wan');

		if (zone) {
			const nets = list(zone, 'network');

			if (!('wan2' in nets))
				b.set('firewall', zone['.name'], { network: [...nets, 'wan2'] });
		}
	}
}

/**
 * Upstream Wi-Fi (`WizardWwan`): a `sta` wifi-iface `wwan` on the radio, `network.wwan` (DHCP,
 * metric 30) and its own firewall zone `wwan` (masquerade, input and forward REJECT) with a
 * forwarding from `lan`. Null removes the sta interface.
 */
function wwan_ops(b, ww) {
	if (ww == null) {
		b.remove('wireless', 'wwan');

		if (b.has('network', 'wwan'))
			b.set('network', 'wwan', { disabled: '1' });

		return;
	}

	b.ensure('wireless', 'wifi-iface', 'wwan', {
		device: ww.radio,
		mode: 'sta',
		network: 'wwan',
		ssid: ww.ssid,
		bssid: ww.bssid ?? '',
		encryption: ww.encryption,
		key: ww.encryption == 'none' ? '' : (ww.key ?? ''),
		disabled: '',
	});

	if (b.has('wireless', ww.radio))
		b.set('wireless', ww.radio, { disabled: '' });

	b.ensure('network', 'interface', 'wwan', { proto: 'dhcp', metric: METRIC.wwan, disabled: '' });

	const zv = { name: 'wwan', network: ['wwan'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' };
	const zone = zone_named(b, 'wwan');

	if (zone)
		b.set('firewall', zone['.name'], zv);
	else
		b.ensure('firewall', 'zone', 'orbo_wwan', zv);

	for (let s in sections(b.cfg, 'firewall', 'forwarding'))
		if (opt(s, 'src') == 'lan' && opt(s, 'dest') == 'wwan')
			return;

	b.ensure('firewall', 'forwarding', 'orbo_lan_wwan', { src: 'lan', dest: 'wwan' });
}

function member_name(m) {
	return `${m.interface}_m${m.metric}_w${m.weight}`;
}

/** Points the stock rules (and `default_rule_v4`, created if missing) at `policy`. */
function rules_ops(b, policy) {
	for (let r in RULES)
		if (b.has('mwan3', r))
			b.set('mwan3', r, { use_policy: policy });

	if (!b.has('mwan3', 'default_rule_v4'))
		b.ensure('mwan3', 'rule', 'default_rule_v4', { dest_ip: '0.0.0.0/0', family: 'ipv4', use_policy: policy });
}

/** mwan3 interfaces of uplinks not in `used` are disabled. */
function disable_unused(b, used) {
	for (let id in UPLINKS)
		if (!(id in used) && b.section('mwan3', id)?.['.type'] == 'interface' && opt(b.section('mwan3', id), 'enabled') != '0')
			b.set('mwan3', id, { enabled: '0' });
}

/**
 * Dual WAN (`WizardDual`): one mwan3 interface per member (tracking with `track_ip`, `interval`,
 * `down`, `up` = `down`, `reliability 1`: one answering target is enough), members
 * `<if>_m<metric>_w<weight>`, the policy (`failover`: lowest metric first; `balanced`: same metric
 * shared by weight) with `last_resort default` (main routing table when every member is offline,
 * never a blackhole), and the stock rules pointed at it.
 */
function mwan3_ops(b, d) {
	const names = [], used = [];

	for (let m in d.members) {
		push(names, member_name(m));
		push(used, m.interface);

		b.ensure('mwan3', 'member', member_name(m), { interface: m.interface, metric: `${m.metric}`, weight: `${m.weight}` });
		b.ensure('mwan3', 'interface', m.interface, {
			enabled: '1',
			family: 'ipv4',
			track_ip: [...d.track_ip],
			reliability: '1',
			interval: `${d.interval}`,
			down: `${d.down}`,
			up: `${d.down}`,
		});
	}

	const policy = POLICY[d.policy] ?? 'failover';

	b.ensure('mwan3', 'policy', policy, { use_member: names, last_resort: 'default' });
	rules_ops(b, policy);
	disable_unused(b, used);
}

/** The default rule's policy has an enabled member on uplink `id`. */
function policy_covers(b, id) {
	const policy = opt(b.section('mwan3', 'default_rule_v4'), 'use_policy');

	if (opt(b.section('mwan3', id), 'enabled') != '1')
		return false;

	for (let m in list(b.section('mwan3', policy), 'use_member'))
		if (opt(b.section('mwan3', m), 'interface') == id)
			return true;

	return false;
}

/**
 * One uplink and mwan3 installed. When the default rule's policy already uses that uplink (the
 * stock config with `wan`, or an earlier dual setup), mwan3 is left as it is apart from disabling
 * the uplinks that are gone. Otherwise (WWAN only: the stock policies only know `wan`) policy
 * `single` with that uplink and `last_resort default`, so traffic is never blackholed.
 */
function single_ops(b, id) {
	if (b.cfg?.mwan3 == null)
		return;

	disable_unused(b, [id]);

	if (policy_covers(b, id))
		return;

	const m = { interface: id, metric: 1, weight: 1 };

	if (b.section('mwan3', id)?.['.type'] == 'interface')
		b.set('mwan3', id, { enabled: '1', reliability: '1' });
	else
		b.ensure('mwan3', 'interface', id, { enabled: '1', family: 'ipv4', track_ip: TRACK_DEFAULT, reliability: '1' });

	b.ensure('mwan3', 'member', member_name(m), { interface: id, metric: '1', weight: '1' });
	b.ensure('mwan3', 'policy', POLICY_SINGLE, { use_member: [member_name(m)], last_resort: 'default' });
	rules_ops(b, POLICY_SINGLE);
}

/**
 * Everything the "Internet" step writes (`WizardInternet`, assumed valid). `ports` maps an uplink to
 * the device of its port, e.g. { wan: 'wan', wan2: 'lan1' }; null keeps the configured devices.
 */
function internet_ops(b, inet, ports) {
	for (let u in inet.uplinks ?? [])
		uplink_ops(b, u, ports?.[u.interface]);

	const configured = map(inet.uplinks ?? [], (u) => u.interface);

	if (inet.mode != 'dual' && !('wan2' in configured) && b.has('network', 'wan2') && !ports?.wan2)
		b.set('network', 'wan2', U.off_values(b.now('network', 'wan2'), true));

	wwan_ops(b, inet.wwan);

	if (inet.mode == 'dual' && inet.dual)
		mwan3_ops(b, inet.dual);
	else if (inet.mode == 'wwan')
		single_ops(b, 'wwan');
	else if (length(configured))
		single_ops(b, configured[0]);
}

/** Convenience: the ops `internet_ops` makes against snapshot `cfg`. */
function internet_plan_ops(cfg, inet, ports) {
	const b = builder(cfg);

	internet_ops(b, inet, ports);
	return b.ops();
}

/* ── bridge mode (#232) ──────────────────────────────────────────────── */

/**
 * Bridge mode: the router joins the upstream Wi-Fi (`wwan`) and relays it to its LAN ports with relayd
 * (a pseudo-bridge: ARP proxy, DHCP and broadcast forwarding), so wired devices get addresses from the
 * upstream box and sit on its network. No NAT and no DHCP of the router's own.
 *
 *   network.relay       proto relay, network 'lan' 'wwan', forward_dhcp, forward_bcast (netifd runs relayd)
 *   network.lan         keeps proto static on a fallback subnet (Orbo's own address on the LAN ports);
 *                       the router's address on the box's network is the `wwan` DHCP lease
 *   dhcp.lan            ignore 1, dhcpv4/dhcpv6/ra/ndp disabled (dnsmasq and odhcpd stay off the LAN)
 *   firewall            zone `wwan` input/forward ACCEPT, no masquerade, forwarding wwan → lan (orbo_wwan_lan)
 *   mwan3               interface `wwan` disabled (relayd's host routes must not be policy-routed)
 *   orbo.bridge         what bridge mode changed, to put it back when the router is a router again
 */
const RELAY = 'relay';

/** Orbo's address on the LAN ports in bridge mode, the first that does not overlap the box's network. */
const BRIDGE_FALLBACKS = [{ address: '192.168.254.1', mask: 24 }, { address: '10.254.254.1', mask: 24 }];

const BRIDGE_LABEL = { on: 'Bridge mode', off: 'Router mode' };

/** The settings bridge mode turns off on `dhcp.lan`, saved as `orbo.bridge.dhcp_<option>`. */
const BRIDGE_DHCP = ['ignore', 'dhcpv4', 'dhcpv6', 'ra', 'ndp'];

/** The stock `dhcp.lan` values, put back when nothing was saved (relayd configured by hand). */
const STOCK_DHCP = { ignore: '', dhcpv4: 'server', dhcpv6: 'server', ra: 'server', ndp: '' };

const ROUTED_LAN = { address: '192.168.1.1', mask: 24 };

function cidr_str(c) {
	return `${c.address}/${c.mask}`;
}

/** The router relays the upstream Wi-Fi to its LAN ports (`network.relay` with proto relay). */
function is_bridge(cfg) {
	const r = cfg?.network?.[RELAY];

	return r?.['.type'] == 'interface' && opt(r, 'proto') == 'relay' && opt(r, 'disabled') != '1';
}

/** A Wi-Fi uplink is configured: `wireless.wwan` in sta mode and `network.wwan`, neither disabled. */
function has_wwan(cfg) {
	const w = cfg?.wireless?.wwan, n = cfg?.network?.wwan;

	return type(w) == 'object' && opt(w, 'mode') == 'sta' && opt(w, 'disabled') != '1' &&
		n?.['.type'] == 'interface' && opt(n, 'disabled') != '1';
}

/** The fallback address for a box network `wwan` ({ address, mask } of the Wi-Fi uplink, or null). */
function bridge_fallback(wwan) {
	for (let c in BRIDGE_FALLBACKS)
		if (!wwan || !U.overlaps(c, wwan))
			return { ...c };

	return { ...BRIDGE_FALLBACKS[0] };
}

/**
 * Field errors of `setBridge` args ({ enabled, fallback? }), or null. `facts`: { relayd (installed),
 * wired (a wired uplink is left), wwan ({ address, mask } of the Wi-Fi uplink now, or null) }.
 */
function bridge_errors(cfg, args, facts) {
	const e = {};

	if (type(args?.enabled) != 'bool')
		e.enabled = 'bad-value';
	else if (args.enabled) {
		if (!facts?.relayd)
			e.relayd = 'not-found';

		if (!has_wwan(cfg))
			e.wwan = 'not-found';

		if (facts?.wired)
			e.wan = 'not-allowed';
	}

	const f = args?.fallback;

	if (f != null) {
		const mask_ok = type(f) == 'object' && type(f.mask) == 'int' && f.mask >= 16 && f.mask <= 30;

		if (type(f) != 'object' || !U.is_ipv4(f.address))
			e['fallback.address'] = 'bad-value';
		else if (mask_ok) {
			const n = U.ip_to_int(f.address), net = U.net_of(f.address, f.mask);

			if (n == net || n == net + U.block(f.mask) - 1)
				e['fallback.address'] = 'bad-value';
			else if (facts?.wwan && U.overlaps(f, facts.wwan))
				e['fallback.address'] = 'overlap';
		}

		if (!mask_ok)
			e['fallback.mask'] = 'out-of-range';
	}

	return length(keys(e)) ? e : null;
}

/** The firewall zone of the Wi-Fi uplink, routed (NAT, closed) or bridged (open both ways, no NAT). */
function wwan_zone_ops(b, bridged) {
	const zone = zone_named(b, 'wwan');

	if (zone)
		b.set('firewall', zone['.name'], bridged
			? { input: 'ACCEPT', forward: 'ACCEPT', masq: '', mtu_fix: '' }
			: { input: 'REJECT', forward: 'REJECT', masq: '1', mtu_fix: '1' });

	if (!bridged) {
		b.remove('firewall', 'orbo_wwan_lan');
		return;
	}

	for (let s in sections(b.cfg, 'firewall', 'forwarding'))
		if (opt(s, 'src') == 'wwan' && opt(s, 'dest') == 'lan' && b.has('firewall', s['.name']))
			return;

	b.ensure('firewall', 'forwarding', 'orbo_wwan_lan', { src: 'wwan', dest: 'lan' });
}

/**
 * Bridge mode on or off. `opts`: { fallback: { address, mask } (on: Orbo's address on the LAN ports),
 * lan?: { address, mask } (the router's own LAN address: saved when turning on, put back when turning
 * off; default the current or saved one) }. Off on a router that is not bridged changes nothing.
 */
function bridge_ops(b, on, opts) {
	const lan = b.section('network', 'lan'), pool = b.section('dhcp', 'lan');
	const mwan = b.section('mwan3', 'wwan')?.['.type'] == 'interface' ? b.section('mwan3', 'wwan') : null;

	if (on) {
		if (!is_bridge(b.cfg) || !b.has('orbo', 'bridge')) {
			const saved = { lan_ipaddr: cidr_str(opts?.lan ?? U.iface_cidr(lan) ?? ROUTED_LAN), mwan3_wwan: opt(mwan, 'enabled') ?? '' };

			for (let o in BRIDGE_DHCP)
				saved[`dhcp_${o}`] = opt(pool, o) ?? '';

			b.ensure('orbo', 'bridge', 'bridge', saved);
		}
		else if (opts?.lan)
			b.set('orbo', 'bridge', { lan_ipaddr: cidr_str(opts.lan) });

		if (lan)
			b.set('network', 'lan', { ipaddr: cidr_str(opts?.fallback ?? bridge_fallback(null)), netmask: '' });

		b.ensure('network', 'interface', RELAY, { proto: 'relay', network: ['lan', 'wwan'], forward_dhcp: '1', forward_bcast: '1', disabled: '' });

		if (pool)
			b.set('dhcp', 'lan', { ignore: '1', dhcpv4: 'disabled', dhcpv6: 'disabled', ra: 'disabled', ndp: 'disabled' });

		wwan_zone_ops(b, true);

		if (mwan)
			b.set('mwan3', 'wwan', { enabled: '0' });

		return;
	}

	if (!is_bridge(b.cfg) && !b.has('orbo', 'bridge'))
		return;

	const saved = b.section('orbo', 'bridge');
	const routed = opts?.lan ?? U.parse_cidr(opt(saved, 'lan_ipaddr')) ?? ROUTED_LAN;

	if (lan)
		b.set('network', 'lan', { ipaddr: cidr_str(routed), netmask: '' });

	b.remove('network', RELAY);

	if (pool) {
		const v = {};

		for (let o in BRIDGE_DHCP)
			v[o] = saved ? (opt(saved, `dhcp_${o}`) ?? '') : STOCK_DHCP[o];

		b.set('dhcp', 'lan', v);
	}

	if (has_wwan(b.cfg))
		wwan_zone_ops(b, false);
	else
		b.remove('firewall', 'orbo_wwan_lan');

	if (mwan)
		b.set('mwan3', 'wwan', { enabled: saved ? (opt(saved, 'mwan3_wwan') ?? '') : '1' });

	b.remove('orbo', 'bridge');
}

/** The routed LAN address bridge mode will put back (`orbo.bridge.lan_ipaddr`), or null. */
function bridge_routed_lan(cfg) {
	return U.parse_cidr(opt(cfg?.orbo?.bridge, 'lan_ipaddr'));
}

export {
	UPLINKS,
	METRIC,
	TRACK_DEFAULT,
	POLICY,
	POLICY_SINGLE,
	RULES,
	mask_bits,
	valid_device,
	proto_of,
	dump_entry,
	mwan3_policy,
	mwan3_states,
	speeds_of,
	link_of,
	uplink_status,
	overview,
	MWAN3TRACK,
	live_overview,
	modem_paths,
	modem_info,
	parse_dhcp_probe,
	parse_pppoe,
	detect_result,
	band_of,
	encryption_of,
	quality_of,
	merge_scan,
	wwan_iface,
	wwan_link,
	builder,
	uplink_errors,
	uplink_ops,
	wwan_ops,
	mwan3_ops,
	single_ops,
	internet_ops,
	internet_plan_ops,
	RELAY,
	BRIDGE_FALLBACKS,
	BRIDGE_LABEL,
	is_bridge,
	has_wwan,
	bridge_fallback,
	bridge_errors,
	bridge_ops,
	bridge_routed_lan
};
