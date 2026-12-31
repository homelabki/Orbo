// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of `orbo.mesh` (#250, router/ucode/orbo-mesh.uc): which wpad is installed and what it can
// do (fast roaming 802.11r/k/v, 802.11s mesh), which radios the driver lets mesh, the pairing code, and
// the op generators of the two roles, shared with `orbo.wizard stage`:
//
//   main       hosts the backhaul: wifi-iface `orbo_mesh` (mode mesh, 802.11s, SAE, bridged into lan) on
//              one radio with a fixed channel off radar channels, fast roaming on the Home access points
//   satellite  joins it (wireless: the same `orbo_mesh` on the band and channel of the code; wired: a
//              cable into a LAN port): the LAN bridge gets its address by DHCP from the main router
//              (`network.satellite`, proto dhcp), `network.lan` keeps a fallback address so Orbo stays
//              reachable, no DHCP of its own, the Home Wi-Fi of the main router with fast roaming (and, on
//              a cable, its Guest and Smart home when the code has them, #353; over the mesh link when the
//              main router turned that on, #367, experimental: a VXLAN per network, see vx_attach)
//   ap         access point mode (#345): a wired satellite behind any router, without a pairing code:
//              the same LAN and DHCP changes, but the Home Wi-Fi stays this device's own (fast roaming
//              on, so several access points with the same name hand clients over). Guest and Smart home
//              (#353) on request: tagged on the cable as the main router's VLANs (orbo.ports carry_ops),
//              bridged to this device's Guest and Smart home Wi-Fi, without an address here
//
// What a role replaced is saved in `orbo.mesh` (type `mesh`) and put back when it is turned off.
// No I/O; the plugin reads apk's database, runs `hostapd -v<feature>` and asks nl80211 (or `iw phy`).
// Installed as /usr/share/ucode/orbo/mesh.uc, imported as 'orbo.mesh'.

'use strict';

import * as U from 'orbo.uciops';
import { fit } from 'orbo.wifipass'; // Wi-Fi passwords (#392): no 802.11r where one leads elsewhere
import { carry_ops, carried, routed_ops, VLAN, bridge_name } from 'orbo.ports';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function`.

/**
 * The wpad / hostapd packages, from the OpenWrt hostapd Makefile: `wpad-basic-mbedtls` (the stock
 * one), `wpad-mesh-mbedtls`, `wpad-mbedtls` (full), `wpad-mini`, `hostapd-…` (no supplicant).
 */
const WPAD_RE = /^(wpad|hostapd)(-(basic|mini|mesh))?(-(openssl|wolfssl|mbedtls))?$/;

/** The wpad Orbo installs when mesh is turned on: replaces the stock basic one (feature `mesh`). */
const MESH_PACKAGE = 'wpad-mesh-mbedtls';

function arr(v) {
	return type(v) == 'array' ? v : [];
}

/** { package, kind: 'wpad'|'hostapd', variant: 'basic'|'mini'|'mesh'|'full' } of a package name, or null. */
function wpad_info(name) {
	const m = type(name) == 'string' ? match(name, WPAD_RE) : null;

	if (!m)
		return null;

	return { package: name, kind: m[1], variant: m[3] ?? 'full' };
}

/** The installed wpad (wpad before hostapd, the first in name order) from package names, or null. */
function wpad_of(names) {
	let best = null;

	for (let n in sort([...arr(names)])) {
		const w = wpad_info(n);

		if (w && (!best || (best.kind == 'hostapd' && w.kind == 'wpad')))
			best = w;
	}

	return best;
}

/** Installed package names from apk's text database (/lib/apk/db/installed): its `P:` lines. */
function installed_names(text) {
	const out = [];

	for (let l in split(text ?? '', '\n'))
		if (substr(l, 0, 2) == 'P:')
			push(out, trim(substr(l, 2)));

	return out;
}

/**
 * What the Wi-Fi daemon can do. `w`: wpad_of(); `probe`: { ft, mesh } from `hostapd -v11r` and
 * `wpa_supplicant -vmesh` (true/false, null when the binary is missing or cannot tell). From the
 * hostapd Makefile and its configs: 802.11r is in every variant but mini; 802.11k (radio measurement,
 * neighbour reports) is always built; 802.11v (BSS transition, CONFIG_WNM) and 802.11s with SAE
 * (CONFIG_MESH, the supplicant) only in the full and mesh variants.
 */
function features_of(w, probe) {
	if (!w)
		return { ft: false, rrm: false, wnm: false, mesh: false };

	const full = w.variant == 'full' || w.variant == 'mesh';

	return {
		ft: type(probe?.ft) == 'bool' ? probe.ft : w.variant != 'mini',
		rrm: true,
		wnm: full,
		mesh: type(probe?.mesh) == 'bool' ? probe.mesh : (full && w.kind == 'wpad'),
	};
}

/** Whether nl80211 interface combinations let `t1` and `t2` run at once (two interfaces). */
function combo_allows(combos, t1, t2) {
	for (let c in arr(combos)) {
		if (type(c) != 'object' || (c.maxnum ?? 0) < 2)
			continue;

		const limits = filter(arr(c.limits), (l) => type(l) == 'object' && (l.max ?? 0) >= 1);

		for (let a in limits)
			for (let b in limits)
				if (a.types?.[t1] && b.types?.[t2] && (a != b || a.max >= 2))
					return true;
	}

	return false;
}

/**
 * A radio's mesh support from its nl80211 wiphy messages (a split dump gives several per phy):
 * { mesh: can be a mesh point, mesh_ap: a mesh point and an access point at once }, null when the
 * messages say nothing about interface modes.
 */
function mesh_of_wiphy(msgs) {
	let types = null, combos = [];

	for (let m in arr(msgs)) {
		if (type(m?.supported_iftypes) == 'object')
			types = { ...(types ?? {}), ...m.supported_iftypes };

		for (let c in arr(m?.interface_combinations))
			push(combos, c);
	}

	if (types == null)
		return null;

	const mesh = !!types.mesh_point;

	return { mesh, mesh_ap: mesh && combo_allows(combos, 'mesh_point', 'ap') };
}

const IW_TYPES = { managed: 'managed', AP: 'ap', 'mesh point': 'mesh_point', IBSS: 'ibss', monitor: 'monitor', 'AP/VLAN': 'ap_vlan' };

/** mesh_of_wiphy() from the text of `iw phy <phy> info`; null when it is not that output. */
function mesh_of_iw(text) {
	if (type(text) != 'string' || index(text, 'Wiphy ') < 0)
		return null;

	const lines = split(text, '\n');
	const types = {}, combos = [];
	let found = false;

	for (let i = 0; i < length(lines); i++) {
		if (index(lines[i], 'Supported interface modes:') >= 0) {
			found = true;

			for (let j = i + 1; j < length(lines) && match(lines[j], /^\t\t+ *\* /); j++)
				types[IW_TYPES[trim(replace(lines[j], /^\s*\*\s*/, ''))] ?? trim(lines[j])] = true;
		}

		if (index(lines[i], 'valid interface combinations:') >= 0) {
			let body = '';

			for (let j = i + 1; j < length(lines) && substr(lines[j], 0, 2) == '\t\t'; j++)
				body += ' ' + trim(lines[j]);

			for (let part in slice(split(body, '* '), 1)) {
				const limits = [];

				for (let m in match(part, /#\{([^}]*)\} <= ([0-9]+)/g) ?? []) {
					const t = {};

					for (let name in split(m[1], ','))
						t[IW_TYPES[trim(name)] ?? trim(name)] = true;

					push(limits, { types: t, max: +m[2] });
				}

				const total = match(part, /total <= ([0-9]+)/);

				push(combos, { limits, maxnum: total ? +total[1] : 0 });
			}
		}
	}

	if (!found)
		return null;

	return mesh_of_wiphy([{ supported_iftypes: types, interface_combinations: combos }]);
}

/* ── roles and the pairing code ──────────────────────────────────────── */

/** Section names. */
const MESH_IFACE = 'orbo_mesh';
const SAT_NET = 'satellite';
const STATE = 'mesh';
const SIDE = ['guest', 'iot'];

/**
 * Guest and Smart home over the mesh link (#367): one VXLAN per network between the routers' LANs, with
 * their IPv6 link-local addresses. That is plain IP traffic, so it does not depend on what the Wi-Fi driver
 * does with VLAN tags, needs no address known beforehand (the multicast group finds the others, then
 * learning) and works before the DHCP lease. MTU: 1500 less 70 (IPv6 40, UDP 8, VXLAN 8, Ethernet 14).
 */
const VX = { proto: 'vxlan6', peer6addr: 'ff12::4f72:626f', tunlink: 'lan', port: '4789', mtu: '1430' };
const VX_DHCP = `26,${VX.mtu}`;

const LABEL = { host_on: 'Mesh for satellites', host_off: 'Mesh off', sat_on: 'Satellite mode', sat_off: 'Router mode', ap_on: 'Access point mode', switch_on: 'Switch mode' };

/** Bands Orbo meshes on. 6 GHz is left out: few drivers mesh there. */
const MESH_BANDS = ['2g', '5g'];

/** A fixed channel for the backhaul when the radio is on `auto` or on a radar (DFS) channel. */
const DEFAULT_CHANNEL = { '2g': 6, '5g': 36 };

const CODE_PREFIX = 'ORBO1-';

/** Orbo's address on the LAN ports of a satellite, the first outside the main router's network. */
const FALLBACKS = [{ address: '192.168.254.1', mask: 24 }, { address: '10.254.254.1', mask: 24 }];

/** `dhcp.lan` options a satellite turns off, saved as `orbo.mesh.dhcp_<option>`. */
const DHCP_OPTS = ['ignore', 'dhcpv4', 'dhcpv6', 'ra', 'ndp'];
const STOCK_DHCP = { ignore: '', dhcpv4: 'server', dhcpv6: 'server', ra: 'server', ndp: '' };
const ROUTED_LAN = { address: '192.168.1.1', mask: 24 };

const ENC = ['sae-mixed', 'sae', 'psk2'];

function is_str(v) {
	return type(v) == 'string';
}

/** 'main', 'satellite', 'ap' (access point mode, #345), 'switch' (#401) or 'off', from `orbo.mesh.role`. */
function role_of(cfg) {
	const r = U.opt(cfg?.orbo?.[STATE], 'role');

	return r in ['main', 'satellite', 'ap', 'switch'] ? r : 'off';
}

/** Guest and Smart home networks an access point takes from the cable (#353): `orbo.mesh.side`. */
function side_of(cfg) {
	return is_str(cfg?.orbo?.[STATE]?.side) || type(cfg?.orbo?.[STATE]?.side) == 'array'
		? filter(U.list(cfg.orbo[STATE], 'side'), (n) => n in SIDE) : [];
}

/** The router-mode address of a side network an access point carries (#353), or null. */
function side_cidr(cfg, net) {
	return net in side_of(cfg) ? U.parse_cidr(U.opt(cfg.orbo[STATE], `${net}_ipaddr`)) : null;
}

/** Whether this router is a satellite, an access point (#345) or a switch (#401): its LAN is the upstream router's. */
function is_client(cfg) {
	return role_of(cfg) in ['satellite', 'ap', 'switch'];
}

function is_dfs(band, ch) {
	return band == '5g' && ch >= 52 && ch <= 144;
}

/** Width in MHz of an htmode (default 20). */
function width_of(htmode) {
	const m = match(is_str(htmode) ? htmode : '', /^(HT|VHT|HE|EHT)(20|40|80|160|320)/);

	return m ? +m[2] : 20;
}

/** The htmode of `width` in the radio's own family (HT/VHT/HE/EHT). */
function htmode_for(htmode, band, width) {
	const fam = match(is_str(htmode) ? htmode : '', /^(HT|VHT|HE|EHT)/)?.[1] ?? (band == '2g' ? 'HT' : 'VHT');

	if (fam == 'HT' && width > 40)
		width = 40;

	return `${fam}${width}`;
}

/**
 * The backhaul channel and width of a radio: its own when fixed and off radar channels, else the
 * default of the band. 5 GHz at most 80 MHz (160 MHz always touches a radar channel or 165).
 */
function backhaul_channel(radio) {
	const band = U.opt(radio, 'band');
	const ch = +(U.opt(radio, 'channel') ?? 'auto');
	let width = width_of(U.opt(radio, 'htmode'));

	if (band == '5g' && width > 80)
		width = 80;

	if (band == '2g' && width > 20)
		width = 20;

	const fixed = type(ch) == 'int' && ch > 0 && !is_dfs(band, ch);

	return { channel: fixed ? ch : DEFAULT_CHANNEL[band], width };
}

function b64url(s) {
	return replace(replace(replace(b64enc(s), '+', '-'), '/', '_'), /=+$/, '');
}

function b64url_dec(s) {
	s = replace(replace(s, '-', '+'), '_', '/');

	while (length(s) % 4)
		s += '=';

	return b64dec(s);
}

/** The pairing code a satellite needs: `ORBO1-` + base64url of the JSON of `pair`. */
function encode_code(pair) {
	return CODE_PREFIX + b64url(sprintf('%J', pair));
}

/** Whether `w` is a side network of a pairing code: { s, e, p?, b: bands }. */
function valid_side(w) {
	return type(w) == 'object' && is_str(w.s) && length(w.s) >= 1 && length(w.s) <= 32 &&
		type(w.b) == 'array' && length(w.b) > 0 && !length(filter(w.b, (x) => !(x in ['2g', '5g', '6g']))) &&
		(w.e == 'none' ? w.p == null : (w.e in ENC && is_str(w.p) && length(w.p) >= 8 && length(w.p) <= 64));
}

/**
 * A pairing code → { v, id (mesh id), k (mesh key), b (band), c (channel), w (width), s (Home SSID),
 * e (encryption), p (Wi-Fi password), l (the main router's LAN, CIDR), h (its hostname), n (#353: the side
 * networks its LAN ports carry, { guest?: { s, e, p?, b: bands }, iot? }), m (#367: those its mesh link carries,
 * the same, or `true` for the one in `n`) }, or null.
 */
function decode_code(code) {
	if (!is_str(code))
		return null;

	code = trim(code);

	if (substr(code, 0, length(CODE_PREFIX)) != CODE_PREFIX || length(code) > 1024)
		return null;

	let p = null;

	try {
		p = json(b64url_dec(substr(code, length(CODE_PREFIX))) ?? 'null');
	}
	catch (e) {
		p = null;
	}

	if (type(p) != 'object' || p.v != 1)
		return null;

	if (!is_str(p.id) || !match(p.id, /^[A-Za-z0-9_.-]{1,32}$/) || !is_str(p.k) || length(p.k) < 8 || length(p.k) > 63)
		return null;

	if (!(p.b in MESH_BANDS) || type(p.c) != 'int' || p.c < 1 || p.c > 196 || !(p.w in [20, 40, 80]))
		return null;

	if (!is_str(p.s) || length(p.s) < 1 || length(p.s) > 32 || !(p.e in ENC) || !is_str(p.p) || length(p.p) < 8 || length(p.p) > 64)
		return null;

	if (p.l != null && U.parse_cidr(p.l) == null)
		return null;

	if (p.n != null && type(p.n) != 'object')
		return null;

	for (let net, w in p.n ?? {})
		if (!(net in SIDE) || !valid_side(w))
			return null;

	if (p.m != null && type(p.m) != 'object')
		return null;

	for (let net, w in p.m ?? {})
		if (!(net in SIDE) || !(w === true ? p.n?.[net] != null : valid_side(w)))
			return null;

	return p;
}

/** Access points (`wifi-iface` mode ap) of a network. */
function aps_of(cfg, network) {
	return filter(U.sections(cfg, 'wireless', 'wifi-iface'), (s) =>
		(U.opt(s, 'mode') ?? 'ap') == 'ap' && U.list(s, 'network')[0] == network);
}

/** The radios: [{ name, band }] in section order. */
function radios_of(cfg) {
	return map(U.sections(cfg, 'wireless', 'wifi-device'), (s) => ({ name: s['.name'], band: U.opt(s, 'band') }));
}

/** The fast roaming options (the Wi-Fi screen's, ui/src/routes/wifi/model.ts roamingValues). */
function roaming_values(wnm, enc) {
	return { ieee80211r: '1', ft_over_ds: '0', ft_psk_generate_local: enc == 'psk2' ? '1' : '', ieee80211k: '1', bss_transition: wnm ? '1' : '' };
}

/* ── Guest and Smart home over the mesh link (#367) ──────────────────── */

/** The VXLAN interface of a side network (also its device name: 15 characters at most). */
function vx_of(net) {
	return `orbo_vx_${net}`;
}

/** The side networks with a VXLAN here. */
function vx_nets(cfg) {
	return filter(SIDE, (n) => type(cfg?.network?.[vx_of(n)]) == 'object');
}

/** Orbo's VLAN of the LAN bridge for a side network, e.g. `br-lan.40`. */
function vlan_dev(cfg, net) {
	return `${bridge_name(cfg?.network)}.${VLAN[net]}`;
}

/** The side networks the mesh link can carry: on their own bridge or on Orbo's VLAN of the LAN bridge. */
function vx_able(cfg) {
	return filter(SIDE, (n) => U.opt(cfg?.network?.[n], 'device') in [`br-${n}`, vlan_dev(cfg, n)]);
}

function vx_bridge(b, net) {
	return filter(b.sections('network', 'device'), (s) => U.opt(s, 'name') == `br-${net}`)[0];
}

/**
 * Side network `net` joins its VXLAN. The VXLAN runs over the LAN bridge, so it cannot be a port of it: the
 * network gets (or keeps) a bridge of its own, `br-<net>`, with, on a main router where the network has a
 * VLAN of the LAN bridge, that VLAN as a port. A satellite (`client`) never joins the two: with a cable next
 * to the mesh link that would be a loop. The VXLAN joins the bridge from router/hotplug/iface/20-orbo-mesh,
 * never as a port in UCI: netifd would not create it again after a LAN restart.
 */
function vx_attach(b, net, client) {
	const vlan = vlan_dev(b.cfg, net), br = vx_bridge(b, net), vx = vx_of(net);
	const ports = filter(U.list(br, 'ports'), (p) => p != vlan);

	if (!client && (U.opt(b.now('network', net), 'device') == vlan || vlan in U.list(br, 'ports')))
		push(ports, vlan);

	b.ensure('network', 'device', br?.['.name'] ?? `orbo_br_${net}`, { name: `br-${net}`, type: 'bridge', bridge_empty: '1', ports });
	b.ensure('network', 'interface', vx, { ...VX, vid: VLAN[net] });
	b.set('network', net, { device: `br-${net}` });
}

/** The reverse of vx_attach. */
function vx_detach(b, net) {
	const vlan = vlan_dev(b.cfg, net), br = vx_bridge(b, net), vx = vx_of(net);

	if (!b.has('network', vx))
		return;

	b.remove('network', vx);

	if (vlan in U.list(br, 'ports')) {
		b.set('network', net, { device: vlan });
		b.remove('network', br['.name']);
	}
}

/**
 * Main router: the mesh link carries its side networks, or no longer. Their devices are told the smaller MTU
 * (DHCP option 26; odhcpd announces the bridge's by itself) and their zone clamps TCP to it, for the devices
 * that ignore the option.
 */
function host_side_ops(b, on) {
	const nets = on ? vx_able(b.cfg) : vx_nets(b.cfg), had = vx_nets(b.cfg), st = b.section('orbo', STATE);

	for (let n in nets) {
		const pool = filter(b.sections('dhcp', 'dhcp'), (s) => U.opt(s, 'interface') == n)[0];
		const zone = filter(b.sections('firewall', 'zone'), (s) => n in U.list(s, 'network'))[0];
		const others = filter(U.list(pool, 'dhcp_option'), (o) => o != VX_DHCP);

		if (on)
			vx_attach(b, n);
		else
			vx_detach(b, n);

		if (pool)
			b.set('dhcp', pool['.name'], { dhcp_option: on ? [...others, VX_DHCP] : others });

		if (zone && on && !(n in had) && U.opt(zone, 'mtu_fix') != '1') {
			b.set('firewall', zone['.name'], { mtu_fix: '1' });
			b.set('orbo', STATE, { [`${n}_mtu_fix`]: '1' });
		}
		else if (!on && U.opt(st, `${n}_mtu_fix`) == '1') {
			if (zone)
				b.set('firewall', zone['.name'], { mtu_fix: '' });

			b.set('orbo', STATE, { [`${n}_mtu_fix`]: '' });
		}
	}
}

/** The Wi-Fi of a side network for the pairing code, { s, e, p?, b: bands }, or null when it is off. */
function side_wifi(cfg, net) {
	const w = { b: [] };

	for (let s in aps_of(cfg, net)) {
		const b = U.opt(cfg?.wireless?.[U.opt(s, 'device')], 'band'), e = U.opt(s, 'encryption') ?? 'none';

		if (U.opt(s, 'disabled') == '1' || !(b in ['2g', '5g', '6g']) || !(e == 'none' || e in ENC))
			continue;

		if (b != '6g' || w.s == null) {
			w.s = U.opt(s, 'ssid') ?? '';
			w.e = e;

			if (e != 'none')
				w.p = U.opt(s, 'key') ?? '';
			else
				delete w.p;
		}

		if (!(b in w.b))
			push(w.b, b);
	}

	return length(w.b) ? w : null;
}

/** The pairing code of a main router (null when it hosts no backhaul). */
function pair_of(cfg) {
	const m = cfg?.wireless?.[MESH_IFACE];

	if (role_of(cfg) != 'main' || type(m) != 'object')
		return null;

	const radio = cfg?.wireless?.[U.opt(m, 'device')];
	const band = U.opt(radio, 'band');
	const home = filter(aps_of(cfg, 'lan'), (s) => U.opt(cfg?.wireless?.[U.opt(s, 'device')], 'band') != '6g')[0] ?? aps_of(cfg, 'lan')[0];
	const lan = U.iface_cidr(cfg?.network?.lan);
	const sys = U.sections(cfg, 'system', 'system')[0];
	let enc = U.opt(home, 'encryption') ?? 'sae-mixed';

	if (!(enc in ENC))
		enc = 'sae-mixed';

	const p = {
		v: 1,
		id: U.opt(m, 'mesh_id'),
		k: U.opt(m, 'key'),
		b: band,
		c: +(U.opt(radio, 'channel') ?? 0),
		w: width_of(U.opt(radio, 'htmode')),
		s: U.opt(home, 'ssid') ?? '',
		e: enc,
		p: U.opt(home, 'key') ?? '',
	};

	if (lan)
		p.l = `${lan.address}/${lan.mask}`;

	if (U.opt(sys, 'hostname'))
		p.h = U.opt(sys, 'hostname');

	// Guest and Smart home, when the LAN ports carry them (#353): a satellite on a cable serves them too.
	const n = {};

	for (let net in carried(cfg?.network)) {
		const w = side_wifi(cfg, net);

		if (w)
			n[net] = w;
	}

	// Left out when a satellite could not read the code with them (an odd password, a code too long).
	if (length(n) && decode_code(encode_code({ ...p, n })))
		p.n = n;

	// The same over the mesh link (#367), for a satellite without a cable.
	const over = {};

	for (let net in vx_nets(cfg)) {
		const w = p.n?.[net] ? true : side_wifi(cfg, net);

		if (w)
			over[net] = w;
	}

	if (length(over) && decode_code(encode_code({ ...p, m: over })))
		p.m = over;

	return p;
}

/** The side networks a satellite serves: those of the code for the cable (#353) or for the mesh link (#367). */
function pair_side(pair, backhaul) {
	const w = backhaul == 'wired' ? pair?.n : pair?.m;

	return filter(SIDE, (n) => w?.[n] != null);
}

/* ── main router: the backhaul ───────────────────────────────────────── */

/**
 * Field errors of `setHost` args ({ enabled, radio?, side? }), or null. `facts`: { wpad: features_of(), radios:
 * [{ radio, band, mesh?, mesh_ap? }], vxlan (its package is installed, #367) }.
 */
function host_errors(cfg, args, facts) {
	const e = {};

	if (type(args?.enabled) != 'bool')
		e.enabled = 'bad-value';
	else if (args.enabled) {
		if (is_client(cfg))
			e.role = 'not-allowed';

		if (!facts?.wpad?.mesh)
			e.package = 'not-found';

		const r = args.radio;
		const s = is_str(r) ? cfg?.wireless?.[r] : null;

		if (!is_str(r) || !length(r))
			e.radio = 'required';
		else if (s?.['.type'] != 'wifi-device')
			e.radio = 'not-found';
		else if (!(U.opt(s, 'band') in MESH_BANDS))
			e.radio = 'bad-value';
		else {
			const caps = filter(facts?.radios ?? [], (x) => x.radio == r)[0];

			if (caps?.mesh === false || caps?.mesh_ap === false)
				e.radio = 'not-supported';
		}

		if (U.opt(s, 'disabled') == '1' && !e.radio)
			e.radio = 'disabled';

		// Guest and Smart home over the mesh link (#367)
		if (args.side != null && type(args.side) != 'bool')
			e.side = 'bad-value';
		else if (args.side) {
			if (!facts?.vxlan)
				e.vxlan = 'not-found';

			if (!length(vx_able(cfg)))
				e.side = 'not-found';
		}
	}

	return length(keys(e)) ? e : null;
}

/**
 * The backhaul on or off. `opts`: { radio, mesh_id, key, wnm, side? } (on; mesh_id and key are kept from the
 * current `orbo_mesh` when there is one; `side`: Guest and Smart home over the link, #367, unchanged when null). On: the radio gets a fixed channel (backhaul_channel), the
 * Home access points fast roaming. Off: `orbo_mesh` removed, the radio's channel and width put back.
 */
function host_ops(b, on, opts) {
	const cur = b.section('wireless', MESH_IFACE);
	const st = b.section('orbo', STATE);

	if (!on) {
		if (role_of(b.cfg) != 'main' && !cur)
			return;

		const was = U.opt(st, 'radio');

		if (was && b.has('wireless', was))
			b.set('wireless', was, { channel: U.opt(st, 'channel') ?? 'auto', htmode: U.opt(st, 'htmode') ?? U.opt(b.section('wireless', was), 'htmode') });

		host_side_ops(b, false);
		b.remove('wireless', MESH_IFACE);
		b.remove('orbo', STATE);
		return;
	}

	const r = opts.radio, radio = b.section('wireless', r);
	const old = role_of(b.cfg) == 'main' ? U.opt(st, 'radio') : null;

	// Another radio than before: the old one gets its own channel back first.
	if (old && old != r && b.has('wireless', old))
		b.set('wireless', old, { channel: U.opt(st, 'channel') ?? 'auto', htmode: U.opt(st, 'htmode') ?? '' });

	if (old != r)
		b.ensure('orbo', STATE, STATE, { role: 'main', radio: r, channel: U.opt(radio, 'channel') ?? 'auto', htmode: U.opt(radio, 'htmode') ?? '' });

	const band = U.opt(radio, 'band');
	const bh = backhaul_channel(radio);

	b.set('wireless', r, { channel: `${bh.channel}`, htmode: htmode_for(U.opt(radio, 'htmode'), band, bh.width), disabled: '' });

	b.ensure('wireless', 'wifi-iface', MESH_IFACE, {
		device: r,
		mode: 'mesh',
		mesh_id: U.opt(cur, 'mesh_id') ?? opts.mesh_id,
		encryption: 'sae',
		key: U.opt(cur, 'key') ?? opts.key,
		network: 'lan',
		mesh_fwding: '1',
		disabled: '',
	});

	for (let s in aps_of(b.cfg, 'lan'))
		b.set('wireless', s['.name'], fit(b.cfg, s['.name'], roaming_values(opts.wnm, U.opt(s, 'encryption'))));

	if (opts.side != null)
		host_side_ops(b, opts.side);
}

/* ── satellite ───────────────────────────────────────────────────────── */

/** The fallback LAN address of a satellite, outside the main router's LAN (`pair.l`). */
function fallback_of(pair) {
	const main = U.parse_cidr(pair?.l);

	for (let c in FALLBACKS)
		if (!main || !U.overlaps(c, main))
			return { ...c };

	return { ...FALLBACKS[0] };
}

/** The satellite's radio for a code's band: the first radio of that band, or null. */
function satellite_radio(cfg, pair) {
	for (let r in radios_of(cfg))
		if (r.band == pair?.b)
			return r.name;

	return null;
}

/**
 * Field errors of `setSatellite` args ({ enabled, code?, backhaul? }), or null. `facts`: { wpad, radios
 * (as host_errors), bridge (bridge mode is on), vxlan (as host_errors) }.
 */
function satellite_errors(cfg, args, facts) {
	const e = {};

	if (type(args?.enabled) != 'bool')
		e.enabled = 'bad-value';
	else if (args.enabled) {
		if (role_of(cfg) == 'main')
			e.role = 'not-allowed';

		if (facts?.bridge)
			e.bridge = 'not-allowed';

		const pair = decode_code(args.code);

		if (!is_str(args.code) || !length(trim(args.code)))
			e.code = 'required';
		else if (!pair)
			e.code = 'bad-value';

		if (!(args.backhaul in ['wireless', 'wired']))
			e.backhaul = 'bad-value';
		else if (args.backhaul == 'wireless') {
			if (!facts?.wpad?.mesh)
				e.package = 'not-found';

			if (length(pair_side(pair, 'wireless')) && !facts?.vxlan)
				e.vxlan = 'not-found';

			if (pair) {
				const r = satellite_radio(cfg, pair);
				const caps = filter(facts?.radios ?? [], (x) => x.radio == r)[0];

				if (!r)
					e.radio = 'not-found';
				else if (caps?.mesh === false || caps?.mesh_ap === false)
					e.radio = 'not-supported';
			}
		}
	}

	return length(keys(e)) ? e : null;
}

/**
 * access point mode (#345): field errors of turning it on or off ({ enabled }), or null. `facts`: { bridge }.
 * A satellite may become an access point (and back) directly; the main router of satellites may not.
 */
function ap_errors(cfg, args, facts) {
	const e = {};

	if (type(args?.enabled) != 'bool')
		e.enabled = 'bad-value';
	else if (args.enabled) {
		if (role_of(cfg) == 'main')
			e.role = 'not-allowed';

		if (facts?.bridge)
			e.bridge = 'not-allowed';
	}

	return length(keys(e)) ? e : null;
}

/**
 * Access point (#353): the side networks `side` come tagged on the cable and have no address here: the
 * main router hands out theirs and filters them, and their devices cannot reach this one. Networks in
 * `was` but not in `side` become routed ones again. Returns the networks carried (those this router has).
 * `mesh`: a satellite takes them from the mesh link instead (#367), and no LAN port carries them.
 */
function side_ops(b, side, was, mesh) {
	const st = b.section('orbo', STATE);

	side = filter(side, (n) => b.has('network', n));

	for (let n in was)
		if (!mesh || !(n in side))
			vx_detach(b, n);

	if (length(side) || length(was))
		if (!carry_ops(b, mesh ? [] : side) && !mesh)
			side = [];

	for (let n in SIDE) {
		const pool = filter(b.sections('dhcp', 'dhcp'), (s) => U.opt(s, 'interface') == n)[0]?.['.name'];

		if (n in side) {
			const cur = b.now('network', n);

			if (!(n in was)) {
				const c = U.iface_cidr(cur);

				b.set('orbo', STATE, {
					[`${n}_ipaddr`]: c ? `${c.address}/${c.mask}` : '',
					[`${n}_ip6assign`]: U.opt(cur, 'ip6assign') ?? '',
					[`${n}_ignore`]: pool ? (U.opt(b.section('dhcp', pool), 'ignore') ?? '') : '',
					[`${n}_device`]: mesh ? (U.opt(cur, 'device') ?? '') : '',
				});
			}

			b.set('network', n, { ...(mesh ? {} : { device: vlan_dev(b.cfg, n) }), proto: 'none', ipaddr: '', netmask: '', ip6assign: '' });

			if (mesh)
				vx_attach(b, n, true);
			else
				b.remove('network', `orbo_br_${n}`);

			if (pool)
				b.set('dhcp', pool, { ignore: '1' });
		}
		else if (n in was) {
			b.set('network', n, { proto: 'static', ipaddr: U.opt(st, `${n}_ipaddr`) ?? '', netmask: '', ip6assign: U.opt(st, `${n}_ip6assign`) ?? '' });

			const dev = U.opt(st, `${n}_device`);	// before the mesh link (#367)

			if (dev && dev != `br-${n}`) {
				b.set('network', n, { device: dev });
				b.remove('network', `orbo_br_${n}`);
			}

			if (pool)
				b.set('dhcp', pool, { ignore: U.opt(st, `${n}_ignore`) ?? '' });

			b.set('orbo', STATE, { [`${n}_ipaddr`]: '', [`${n}_ip6assign`]: '', [`${n}_ignore`]: '', [`${n}_device`]: '' });
		}
	}

	return side;
}

/**
 * Satellite mode on or off. `opts` (on): { pair (decode_code), backhaul, wnm, fallback? }; access point
 * mode (#345) is `opts.ap` (no pair, no backhaul, the Home Wi-Fi kept, fast roaming added to it), with
 * `opts.side` the side networks it carries (#353, ['guest', 'iot']). A
 * satellite becoming an access point (or back) keeps what router mode saved. The ports
 * Switch mode (#401) is access point mode with `opts.role = 'switch'`: every side network this router has is
 * carried, the ports' VLANs are the caller's (orbo.switchmode vlan_ops, after this); `opts.roles` (off, leaving
 * switch mode) are the ports' roles, so that Guest and Smart home ports get a routed network again. The ports
 * all becoming LAN ports is the caller's (orbo.ports port_ops, it needs the board). Off: the saved LAN
 * address and DHCP back, `network.satellite` and the backhaul removed, Guest and Smart home Wi-Fi on
 * again; the Home Wi-Fi keeps the main router's name.
 */
function satellite_ops(b, on, opts) {
	const lan = b.section('network', 'lan'), pool = b.section('dhcp', 'lan');
	const st = b.section('orbo', STATE);
	const is_sat = is_client(b.cfg);

	if (!on) {
		if (!is_sat)
			return;

		const routed = U.parse_cidr(U.opt(st, 'lan_ipaddr')) ?? ROUTED_LAN;

		side_ops(b, [], side_of(b.cfg));

		if (role_of(b.cfg) == 'switch') {
			carry_ops(b, []);	// trunk ports become Home ports
			routed_ops(b, opts?.roles ?? {});
		}

		if (lan)
			b.set('network', 'lan', { ipaddr: `${routed.address}/${routed.mask}`, netmask: '' });

		b.remove('network', SAT_NET);

		if (pool) {
			const v = {};

			for (let o in DHCP_OPTS)
				v[o] = U.opt(st, `dhcp_${o}`) ?? STOCK_DHCP[o];

			b.set('dhcp', 'lan', v);
		}

		for (let n in U.list(st, 'aps_off'))	// (a set on a section gone since does nothing)
			if (b.has('wireless', n))
				b.set('wireless', n, { disabled: '' });

		const r = U.opt(st, 'radio');

		if (r && b.has('wireless', r))
			b.set('wireless', r, { channel: U.opt(st, 'channel') ?? 'auto', htmode: U.opt(st, 'htmode') ?? U.opt(b.section('wireless', r), 'htmode') });

		b.remove('wireless', MESH_IFACE);
		b.remove('orbo', STATE);
		return;
	}

	const ap = !!opts.ap, role = ap ? (opts.role ?? 'ap') : 'satellite';
	const pair = ap ? null : opts.pair;
	const fb = opts.fallback ?? fallback_of(pair);
	const radio = !ap && opts.backhaul == 'wireless' ? satellite_radio(b.cfg, pair) : null;

	if (!is_sat) {
		const saved = { role, lan_ipaddr: '' };
		const cidr = U.iface_cidr(lan) ?? ROUTED_LAN;

		saved.lan_ipaddr = `${cidr.address}/${cidr.mask}`;

		for (let o in DHCP_OPTS)
			saved[`dhcp_${o}`] = U.opt(pool, o) ?? '';

		b.ensure('orbo', STATE, STATE, saved);
	}

	// The radio of the wireless backhaul: its channel saved (once), to put back.
	const was_radio = is_sat ? U.opt(st, 'radio') : null;

	if (radio && radio != was_radio) {
		const rs = b.section('wireless', radio);

		b.set('orbo', STATE, { radio, channel: U.opt(rs, 'channel') ?? 'auto', htmode: U.opt(rs, 'htmode') ?? '' });
	}
	else if (!radio && was_radio)
		b.set('orbo', STATE, { radio: '', channel: '', htmode: '' });

	if (was_radio && was_radio != radio && b.has('wireless', was_radio))
		b.set('wireless', was_radio, { channel: U.opt(st, 'channel') ?? 'auto', htmode: U.opt(st, 'htmode') ?? '' });

	if (role_of(b.cfg) == 'switch' && role != 'switch')
		carry_ops(b, []);	// the trunk ports' tags

	b.set('orbo', STATE, { role, backhaul: ap ? 'wired' : opts.backhaul, code: ap ? '' : encode_code(pair) });

	// Side networks on the cable (#353) or the mesh link (#367), before `satellite` takes the LAN's device (VLAN filtering moves it).
	const side = side_ops(b, role == 'switch' ? SIDE : ap ? arr(opts.side) : pair_side(pair, opts.backhaul), is_sat ? side_of(b.cfg) : [], radio != null);

	b.set('orbo', STATE, { side });

	if (lan) {
		b.set('network', 'lan', { proto: 'static', ipaddr: `${fb.address}/${fb.mask}`, netmask: '', gateway: '' });
		b.ensure('network', 'interface', SAT_NET, { device: U.opt(b.now('network', 'lan'), 'device') ?? 'br-lan', proto: 'dhcp', disabled: '' });
	}

	if (pool)
		b.set('dhcp', 'lan', { ignore: '1', dhcpv4: 'disabled', dhcpv6: 'disabled', ra: 'disabled', ndp: 'disabled' });

	// The main router's Home Wi-Fi, with fast roaming, on every radio. The wizard writes the access
	// points itself (`opts.home_aps`: [{ name, band }]); only the roaming options are added to them.
	const live = (net) => filter(aps_of(b.cfg, net), (s) => b.has('wireless', s['.name']));
	const homes = live('lan');

	for (let a in opts.home_aps ?? [])
		b.set('wireless', a.name, fit(b.cfg, a.name, roaming_values(opts.wnm, a.band == '6g' ? 'sae' : (ap ? a.encryption : pair.e))));

	// access point mode (#345): this device's own Home Wi-Fi, with fast roaming.
	if (ap && !opts.home_aps)
		for (let s in homes)
			b.set('wireless', s['.name'], fit(b.cfg, s['.name'], roaming_values(opts.wnm, U.opt(s, 'encryption'))));

	for (let r in (opts.home_aps || ap ? [] : radios_of(b.cfg))) {
		if (!(r.band in ['2g', '5g', '6g']))
			continue;

		const enc = r.band == '6g' ? 'sae' : pair.e;
		const v = { ssid: pair.s, encryption: enc, key: pair.p, disabled: '', hidden: '', ...roaming_values(opts.wnm, enc) };
		const mine = filter(homes, (s) => U.opt(s, 'device') == r.name);

		if (length(mine))
			for (let s in mine)
				b.set('wireless', s['.name'], fit(b.cfg, s['.name'], v));
		else
			b.ensure('wireless', 'wifi-iface', b.has('wireless', `lan_${r.band}`) ? `orbo_lan_${r.band}` : `lan_${r.band}`, { device: r.name, mode: 'ap', network: 'lan', ...v });

		b.set('wireless', r.name, { disabled: '' });
	}

	// Guest and Smart home Wi-Fi stay on the main router (their networks are routed there), unless the
	// cable (#353) or the mesh link (#367) brings them. The access points turned off are saved, to turn on again in router mode.
	const was_off = is_sat ? U.list(st, 'aps_off') : [], off = [];

	for (let net in side) {
		const mine = filter(b.sections('wireless', 'wifi-iface'), (s) => (U.opt(s, 'mode') ?? 'ap') == 'ap' && U.list(s, 'network')[0] == net);

		if (ap) {
			for (let s in mine)
				b.set('wireless', s['.name'], fit(b.cfg, s['.name'], roaming_values(opts.wnm, U.opt(s, 'encryption'))));

			continue;
		}

		// A satellite (#353): the main router's network, on the same bands.
		const w = opts.backhaul == 'wired' || pair.m[net] === true ? pair.n[net] : pair.m[net];

		for (let r in radios_of(b.cfg)) {
			const here = filter(mine, (s) => U.opt(s, 'device') == r.name);

			if (!(r.band in w.b) || (r.band == '6g' && w.e == 'none')) {
				for (let s in here)
					b.set('wireless', s['.name'], { disabled: '1' });

				continue;
			}

			const enc = r.band == '6g' ? 'sae' : w.e;
			const v = { ssid: w.s, encryption: enc, key: w.p ?? '', disabled: '', hidden: '', isolate: '1', ...roaming_values(opts.wnm, enc) };

			if (w.e == 'none')
				for (let o in ['ieee80211r', 'ft_over_ds', 'ft_psk_generate_local'])
					v[o] = '';	// not on open networks

			if (length(here))
				for (let s in here)
					b.set('wireless', s['.name'], fit(b.cfg, s['.name'], v));
			else
				b.ensure('wireless', 'wifi-iface', `${net}_${r.band}`, { device: r.name, mode: 'ap', network: net, ...v });
		}
	}

	for (let net in filter(SIDE, (n) => !(n in side)))
		for (let s in aps_of(b.cfg, net)) {
			if (s['.name'] in was_off || U.opt(s, 'disabled') != '1')
				push(off, s['.name']);

			if (b.has('wireless', s['.name']))
				b.set('wireless', s['.name'], { disabled: '1' });
		}

	b.set('orbo', STATE, { aps_off: off });

	if (radio) {
		const rs = b.section('wireless', radio);

		b.set('wireless', radio, { channel: `${pair.c}`, htmode: htmode_for(U.opt(rs, 'htmode'), pair.b, pair.w), disabled: '' });
		b.ensure('wireless', 'wifi-iface', MESH_IFACE, {
			device: radio, mode: 'mesh', mesh_id: pair.id, encryption: 'sae', key: pair.k, network: 'lan', mesh_fwding: '1', disabled: '',
		});
	}
	else
		b.remove('wireless', MESH_IFACE);
}

/* ── peers: the backhaul's other ends (network map) ──────────────────── */

/** Mbit/s of an iw bitrate ("866.7 MBit/s VHT-MCS 9 80MHz short GI VHT-NSS 2"), or null. */
function mbit(v) {
	const m = match(v ?? '', /([0-9.]+) MBit\/s/);

	return m ? +m[1] : null;
}

/**
 * `iw dev <mesh> station dump` → [{ mac, signal?, rx_rate?, tx_rate?, expected?, plink?, inactive?,
 * connected? }]: dBm, Mbit/s, the peer link state (ESTAB when up), ms since the last frame, seconds.
 */
function parse_stations(text) {
	const out = [];
	let cur = null;

	for (let l in split(text ?? '', '\n')) {
		const st = match(l, /^Station ([0-9a-fA-F:]{17})/);

		if (st) {
			cur = { mac: uc(st[1]) };
			push(out, cur);
			continue;
		}

		if (!cur)
			continue;

		const kv = match(l, /^\s+([a-z ]+):\s*(.*)$/);

		if (!kv)
			continue;

		const k = kv[1], v = trim(kv[2]);
		let m;

		switch (k) {
		case 'signal':
			m = match(v, /^(-?[0-9]+)/);

			if (m)
				cur.signal = +m[1];

			break;

		case 'rx bitrate':
			cur.rx_rate = mbit(v);
			break;

		case 'tx bitrate':
			cur.tx_rate = mbit(v);
			break;

		case 'expected throughput':
			m = match(v, /^([0-9.]+)/);

			if (m)
				cur.expected = +m[1];

			break;

		case 'mesh plink':
			cur.plink = v;
			break;

		case 'inactive time':
			m = match(v, /^([0-9]+)/);

			if (m)
				cur.inactive = +m[1];

			break;

		case 'connected time':
			m = match(v, /^([0-9]+)/);

			if (m)
				cur.connected = +m[1];

			break;
		}
	}

	for (let p in out)
		for (let k in ['rx_rate', 'tx_rate'])
			if (p[k] == null)
				delete p[k];

	return out;
}

/** `iw dev <mesh> mpath dump` → [{ dest, next_hop, metric?, hops? }] (header line skipped). */
function parse_mpaths(text) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		const f = filter(split(trim(l), /[ \t]+/), (x) => length(x));

		if (length(f) < 3 || !match(f[0], /^[0-9a-fA-F:]{17}$/) || !match(f[1], /^[0-9a-fA-F:]{17}$/))
			continue;

		const e = { dest: uc(f[0]), next_hop: uc(f[1]) };

		if (match(f[4] ?? '', /^[0-9]+$/))
			e.metric = +f[4];

		if (match(f[10] ?? '', /^[0-9]+$/))
			e.hops = +f[10];

		push(out, e);
	}

	return out;
}

/**
 * The mesh peers for the map: the stations with an established peer link (ESTAB), strongest first,
 * each with `hops` 1; nodes reached through another one (mpath next hop ≠ dest) added with `via`.
 */
function peers_of(stations, mpaths) {
	const out = sort(filter(stations ?? [], (p) => p.plink == null || p.plink == 'ESTAB'),
		(a, b) => (b.signal ?? -100) - (a.signal ?? -100) || (a.mac < b.mac ? -1 : 1));
	const seen = {};

	for (let p in out) {
		p.hops = 1;
		seen[p.mac] = true;
	}

	for (let m in mpaths ?? [])
		if (!seen[m.dest] && m.next_hop != m.dest && m.next_hop != '00:00:00:00:00:00') {
			seen[m.dest] = true;
			push(out, { mac: m.dest, via: m.next_hop, hops: m.hops ?? 2, ...(m.metric != null ? { metric: m.metric } : {}) });
		}

	return out;
}

export {
	MESH_PACKAGE,
	wpad_info,
	wpad_of,
	installed_names,
	features_of,
	combo_allows,
	mesh_of_wiphy,
	mesh_of_iw,
	MESH_IFACE,
	SAT_NET,
	STATE,
	LABEL,
	MESH_BANDS,
	DEFAULT_CHANNEL,
	FALLBACKS,
	role_of,
	is_client,
	is_dfs,
	width_of,
	htmode_for,
	backhaul_channel,
	encode_code,
	decode_code,
	pair_of,
	roaming_values,
	aps_of,
	host_errors,
	host_ops,
	fallback_of,
	satellite_radio,
	satellite_errors,
	ap_errors,
	side_of,
	side_cidr,
	pair_side,
	VX,
	vx_of,
	vx_nets,
	vx_able,
	vx_attach,
	host_side_ops,
	satellite_ops,
	parse_stations,
	parse_mpaths,
	peers_of
};
