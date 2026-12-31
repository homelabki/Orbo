// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of `orbo.wifipass` (#392, router/ucode/orbo-wifipass.uc): several passwords on one Wi-Fi name,
// each with a name, leading to Home, Guest or Smart home. Also used by orbo.wifisync (access points, #354).
//
// How OpenWrt does it (any wpad, the stock wpad-basic-mbedtls included): hostapd reads more WPA2 passwords from
// the file `option wpa_psk_file` names, each with a VLAN; a `wifi-vlan` section ties a VLAN to a network.
//   /etc/orbo-wifi-<random>.psk    keyid=<id> [vlanid=<vid>] 00:00:00:00:00:00 <password>
//   wireless.<ap>.wpa_psk_file     that file, on each 2.4 and 5 GHz access point of the network
//   wireless.orbo_vlan_<net>       name, vid, network, list iface (never empty: that would mean every one)
//   orbo.wifi_pass_<id>            name, to, ssid, added: what may be read by anybody who can sign in
//
// The passwords are not in UCI (`wifi-station` sections), because every account may read `wireless`. A file is
// never changed: a new password makes a new one, so a rollback finds the old one again. It is in /etc itself, not in
// a folder: when it is missing the wifi scripts make an empty one, and the network's own password still works; a
// missing folder would stop the network.
//
// Limits that come from hostapd and the drivers:
// - WPA3 (SAE) cannot tell which password a device means, so the network becomes WPA2. 6 GHz (WPA3 only)
//   keeps the network's own password.
// - 802.11r forgets the VLAN when a device roams (it would land on the network's own): off with such a password.
// - a radio whose driver has no AP_VLAN (ath11k, ath12k) cannot lead elsewhere, and its network would not start
//   with a wifi-vlan: never written without having asked the driver (capable).
//
// No I/O but capable(), which gets its functions. Installed as /usr/share/ucode/orbo/wifipass.uc.

'use strict';

import * as U from 'orbo.uciops';

const NETS = ['lan', 'guest', 'iot'];
/** Interface names are 15 characters at most (phy0.1-ap0-g): one letter. */
const VLAN = { lan: { name: 'h', vid: '101' }, guest: { name: 'g', vid: '102' }, iot: { name: 's', vid: '103' } };
const FILE_RE = /^\/etc\/orbo-wifi-[0-9a-f]{16}\.psk$/;
const LINE_RE = /^keyid=([0-9a-f]{8}) (vlanid=([0-9]+) )?00:00:00:00:00:00 ([!-~]{8,63})$/;
/** Each costs a slow access point some 50 ms when its Wi-Fi starts. */
const MAX = 32;
/** Security types that can become WPA2. */
const ENC = ['sae-mixed', 'sae', 'psk2'];

const is_id = (v) => type(v) == 'string' && match(v, /^[0-9a-f]{8}$/) != null;
/** No space: hostapd's file has none to spare. */
const is_key = (v) => type(v) == 'string' && match(v, /^[!-~]{8,63}$/) != null;
const vlan_section = (net) => `orbo_vlan_${net}`;
const section_of = (id) => `wifi_pass_${id}`;
const new_path = (hex) => `/etc/orbo-wifi-${hex}.psk`;

/* ── the file ────────────────────────────────────────────────────────── */

/** Lines of the file → [{ id, to?, key }]; `to` absent: the network's own. */
function parse(text) {
	const out = [];

	for (let l in split(text ?? '', '\n')) {
		const m = match(l, LINE_RE);

		if (!m)
			continue;

		const to = filter(NETS, (n) => VLAN[n].vid == m[3])[0];

		if (!m[3] || to)
			push(out, { id: m[1], ...(to ? { to } : {}), key: m[4] });
	}

	return out;
}

/** The other way round. Dies on what hostapd would refuse: it would not start the network. */
function format(entries) {
	return join('', map(entries, (e) => {
		if (!is_id(e.id) || !is_key(e.key) || (e.to && !VLAN[e.to]))
			die('bad Wi-Fi password entry');

		return `keyid=${e.id} ${e.to ? `vlanid=${VLAN[e.to].vid} ` : ''}00:00:00:00:00:00 ${e.key}\n`;
	}));
}

/** The file of an access point, or null (none, or not one of ours). */
function file_of(ap) {
	const f = U.opt(ap, 'wpa_psk_file');

	return f && match(f, FILE_RE) ? f : null;
}

/* ── networks ────────────────────────────────────────────────────────── */

const band_of = (cfg, ap) => U.opt(cfg.wireless?.[U.opt(ap, 'device')], 'band');
const wpa2_able = (cfg, ap) => band_of(cfg, ap) != '6g';

/** Wi-Fi networks as the Wi-Fi screen groups them: [{ network, ssid, aps }]. */
function groups(cfg) {
	const out = {};

	for (let s in U.sections(cfg, 'wireless', 'wifi-iface')) {
		const network = U.list(s, 'network')[0], ssid = U.opt(s, 'ssid');

		if ((U.opt(s, 'mode') ?? 'ap') != 'ap' || !(network in NETS) || !ssid)
			continue;

		const g = out[`${network}|${ssid}`] ??= { network, ssid, aps: [] };

		push(g.aps, s);
	}

	return values(out);
}

/** The access points that take the passwords. */
const able = (cfg, g) => filter(g.aps, (s) => wpa2_able(cfg, s));

/** The passwords' file of a network, or null. */
function group_file(cfg, g) {
	return filter(map(able(cfg, g), file_of), (f) => f)[0];
}

/** Passwords somebody set for this network outside Orbo (LuCI): `wifi-station` sections, another file. */
function foreign(cfg, g) {
	const names = map(g.aps, (s) => s['.name']);

	if (length(filter(g.aps, (s) => U.opt(s, 'wpa_psk_file') && !file_of(s))))
		return true;

	return length(filter(U.sections(cfg, 'wireless', 'wifi-station'), (s) => {
		const on = U.list(s, 'iface');

		return !length(on) || length(filter(on, (n) => n in names));
	})) > 0;
}

/** Why passwords cannot be added to a network, or null. */
function reason_of(cfg, g) {
	const aps = able(cfg, g);

	if (!length(aps))
		return '6g';

	if (length(filter(g.aps, (s) => (U.opt(s, 'encryption') ?? 'none') == 'none')))
		return 'open';

	if (foreign(cfg, g) || length(filter(g.aps, (s) => !(U.opt(s, 'encryption') in ENC))))
		return 'unsupported';

	return null;
}

/**
 * Where a password of network `g` can lead: { <net>: 'ok' | 'no-network' | 'radio' (its driver cannot) | 'off' (not
 * known while the Wi-Fi is off) }. `caps`: capable().
 */
function targets(cfg, g, caps) {
	const out = {}, radios = map(able(cfg, g), (s) => U.opt(s, 'device'));

	for (let net in NETS) {
		const s = cfg.network?.[net];

		out[net] = net == g.network ? 'ok'
			: !s || U.opt(s, 'disabled') == '1' || index(U.opt(s, 'device') ?? '', 'br-') != 0 ? 'no-network'
			: length(filter(radios, (r) => caps[r] === false)) ? 'radio'
			: length(filter(radios, (r) => caps[r] == null)) ? 'off' : 'ok';
	}

	return out;
}

/**
 * Whether each radio's driver can lead devices elsewhere (AP_VLAN): { <radio>: true | false }, absent when not
 * known (radio off, no nl80211). `status`: `network.wireless status`; `nl`: the nl80211 module, or null.
 */
function capable(status, readfile, nl) {
	const out = {};

	for (let radio, r in status ?? {}) {
		const ifname = filter(map(r?.interfaces ?? [], (i) => i?.ifname), (n) => n)[0];
		const idx = ifname && nl ? trim(readfile(`/sys/class/net/${ifname}/phy80211/index`) ?? '') : '';

		if (!match(idx, /^[0-9]+$/))
			continue;

		let info = null;

		try {
			info = nl.request(nl.const.NL80211_CMD_GET_WIPHY, nl.const.NLM_F_DUMP, { wiphy: +idx, split_wiphy_dump: true });
		}
		catch (e) {
			info = null;
		}

		if (type(info) == 'array')
			info = filter(info, (i) => i?.supported_iftypes)[0];

		if (type(info?.supported_iftypes) == 'object')
			out[radio] = !!info.supported_iftypes.ap_vlan;
	}

	return out;
}

/* ── ops ─────────────────────────────────────────────────────────────── */

const NO_FT = { ieee80211r: '', ft_over_ds: '', ft_psk_generate_local: '' };

/**
 * The networks `nets` for the access points `aps` ([{ name, radio }]). One whose radio cannot is left out, one not
 * known stays as it is. A section is never left without an access point: it would then apply to all of them.
 */
function vlan_ops(b, aps, nets, caps) {
	for (let net in nets) {
		const name = vlan_section(net), old = b.now('wireless', name);
		let on = filter(U.list(old, 'iface'), (n) => b.has('wireless', n));

		for (let a in aps) {
			if (caps[a.radio] === false)
				on = filter(on, (n) => n != a.name);
			else if (caps[a.radio] && !(a.name in on))
				push(on, a.name);
		}

		if (length(on))
			b.ensure('wireless', 'wifi-vlan', name, { ...VLAN[net], network: net, iface: on });
		else if (old)
			b.remove('wireless', name);
	}
}

/** Whether an access point has passwords that lead elsewhere (or had): no 802.11r on it. */
function no_roaming(cfg, name) {
	return file_of(cfg.wireless?.[name]) != null &&
		length(filter(NETS, (n) => name in U.list(cfg.wireless?.[vlan_section(n)], 'iface'))) > 0;
}

/**
 * Options another screen is about to write on an access point, made to fit its passwords: WPA2 stays WPA2, and no
 * 802.11r where a password leads elsewhere. An open network stays as asked.
 */
function fit(cfg, name, values) {
	const out = { ...values };

	if (file_of(cfg.wireless?.[name]) && out.encryption in ENC && wpa2_able(cfg, { ...cfg.wireless[name], ...out }))
		out.encryption = 'psk2';

	return no_roaming(cfg, name) && out.ieee80211r == '1' ? { ...out, ...NO_FT } : out;
}

/** The network the Wi-Fi screen names with one of its access points, or null. */
function group_at(cfg, section) {
	return filter(groups(cfg), (g) => section in map(g.aps, (s) => s['.name']))[0];
}

function clean_name(v) {
	v = type(v) == 'string' ? trim(v) : '';

	return length(v) >= 1 && length(v) <= 64 && !match(v, /[[:cntrl:]]/) ? v : null;
}

/**
 * Field errors of `add`, or null. `entries`: the network's passwords as staged; `live`: those in use now. One that
 * is being revoked cannot be used again at once: its devices would stay where they are.
 */
function add_errors(cfg, args, entries, live, caps, follows) {
	const e = {}, g = group_at(cfg, args.section), why = g && reason_of(cfg, g);

	if (follows)
		e.role = 'not-allowed';

	if (!g)
		e.section = 'not-found';
	else if (why)
		e.section = why;

	const passes = U.sections(cfg, 'orbo', 'wifi_pass');

	if (clean_name(args.name) == null)
		e.name = length(trim(`${args.name ?? ''}`)) ? 'bad-value' : 'required';
	else if (length(filter(passes, (p) => U.opt(p, 'name') == clean_name(args.name))))
		e.name = 'exists';

	if (!(args.to in NETS))
		e.to = length(args.to ?? '') ? 'bad-value' : 'required';
	else if (g && !why) {
		const t = targets(cfg, g, caps)[args.to];

		if (t != 'ok')
			e.to = t;
	}

	if (length(args.key ?? '')) {
		if (!is_key(args.key))
			e.key = 'bad-value';
		else if (g && (length(filter(g.aps, (s) => U.opt(s, 'key') == args.key)) ||
		    length(filter([...entries, ...live], (x) => x.key == args.key))))
			e.key = 'exists';
	}

	if (length(passes) >= MAX)
		e.passwords = 'too-many';

	return length(e) ? e : null;
}

/** Ops that give network `g` the file `path` with a new password `p` = { id, name, to, added }. */
function add_ops(b, g, p, path, caps) {
	const cfg = b.cfg, aps = able(cfg, g), away = p.to != g.network;

	for (let s in aps)
		b.set('wireless', s['.name'], {
			wpa_psk_file: path, encryption: 'psk2',
			...(!away && U.opt(s, 'ieee80211r') == '1' ? { ft_psk_generate_local: '1' } : {}),
		});

	if (away) {
		for (let s in g.aps)
			b.set('wireless', s['.name'], NO_FT);

		// All of them at once: adding one later would restart the radio.
		const t = targets(cfg, g, caps);

		vlan_ops(b, map(aps, (s) => ({ name: s['.name'], radio: U.opt(s, 'device') })),
			filter(NETS, (n) => n != g.network && t[n] == 'ok'), caps);
	}

	b.ensure('orbo', 'wifi_pass', section_of(p.id), { name: p.name, to: p.to, ssid: g.ssid, added: `${p.added}` });
}

/** The network with password `id`: { g, path, entries }, or null. `load(path)`: a file's text. */
function find(cfg, id, load) {
	for (let g in groups(cfg)) {
		const path = group_file(cfg, g), entries = path ? parse(load(path)) : [];

		if (length(filter(entries, (e) => e.id == id)))
			return { g, path, entries };
	}

	return null;
}

/** Ops that revoke password `id`. `path`: the file with the others, null when it was the last. */
function revoke_ops(b, at, id, path) {
	for (let s in at?.g?.aps ?? [])
		if (file_of(s))
			b.set('wireless', s['.name'], { wpa_psk_file: path ?? '' });

	b.remove('orbo', section_of(id));
}

/** Files of ours that `cfgs` still name. */
function used_files(cfgs) {
	const out = {};

	for (let cfg in cfgs)
		for (let s in U.sections(cfg, 'wireless', 'wifi-iface'))
			if (file_of(s))
				out[file_of(s)] = true;

	return out;
}

/* ── what the screen shows ───────────────────────────────────────────── */

/**
 * State of a password: `ok`, or why it does not work: `lost` (not in the network's file: network removed, old backup
 * restored), `security` (not WPA2 any more), `roaming` (802.11r is on: it could lead to the wrong network), `network`
 * (what it leads to is gone, or cut off from it), `off` (Wi-Fi off).
 */
function state_of(cfg, g, e) {
	const aps = filter(able(cfg, g), (s) => file_of(s));
	const on = filter(aps, (s) => U.opt(s, 'disabled') != '1' && U.opt(cfg.wireless[U.opt(s, 'device')], 'disabled') != '1');

	if (length(filter(aps, (s) => U.opt(s, 'encryption') != 'psk2')))
		return 'security';

	if (e.to) {
		const v = cfg.wireless[vlan_section(e.to)];

		if (!cfg.network?.[e.to] || length(filter(aps, (s) => !(s['.name'] in U.list(v, 'iface')))))
			return 'network';

		if (length(filter(aps, (s) => U.opt(s, 'ieee80211r') == '1')))
			return 'roaming';
	}

	return length(on) ? 'ok' : 'off';
}

/** `status`: no password in it. */
function view(cfg, load, caps, follows) {
	const networks = [], passwords = [], seen = {};

	for (let g in groups(cfg)) {
		const path = group_file(cfg, g), entries = path ? parse(load(path)) : [], why = reason_of(cfg, g);
		const away = length(filter(entries, (e) => e.to)) > 0;

		push(networks, {
			section: g.aps[0]['.name'], ssid: g.ssid, network: g.network,
			...(why ? { reason: why } : { targets: targets(cfg, g, caps) }),
			wpa2: !length(filter(able(cfg, g), (s) => U.opt(s, 'encryption') != 'psk2')),
			roaming: length(filter(g.aps, (s) => U.opt(s, 'ieee80211r') == '1')) > 0,
			six: length(able(cfg, g)) < length(g.aps),
			passwords: length(entries), away,
		});

		for (let e in entries) {
			const s = cfg.orbo?.[section_of(e.id)];

			seen[e.id] = true;
			push(passwords, {
				id: e.id, name: U.opt(s, 'name') ?? e.id, ssid: g.ssid, section: g.aps[0]['.name'], to: e.to ?? g.network,
				added: +(U.opt(s, 'added') ?? 0), state: state_of(cfg, g, e),
			});
		}
	}

	for (let s in U.sections(cfg, 'orbo', 'wifi_pass')) {
		const id = substr(s['.name'], length(section_of('')));

		if (is_id(id) && !seen[id])
			push(passwords, { id, name: U.opt(s, 'name') ?? id, ssid: U.opt(s, 'ssid') ?? '', to: U.opt(s, 'to') ?? 'lan', added: +(U.opt(s, 'added') ?? 0), state: 'lost' });
	}

	return { ready: !follows, ...(follows ? { reason: 'follower' } : {}), max: MAX, networks, passwords };
}

/* ── access points that follow (#354) ────────────────────────────────── */

/** The passwords as sent to them: [[id, to or '', password]]. */
const pack = (entries) => map(entries, (e) => [e.id, e.to ?? '', e.key]);

/** Whether a list received is one: it is written to a file hostapd reads. */
function valid_pack(list) {
	return type(list) == 'array' && length(list) <= MAX && !length(filter(list, (e) =>
		type(e) != 'array' || length(e) != 3 || !is_id(e[0]) || !(e[1] == '' || e[1] in NETS) || !is_key(e[2])));
}

/** Entries of a list received for network `net` that can work here: those that lead to a network of this device. */
function unpack(list, net, here) {
	return map(filter(list ?? [], (e) => e[1] == '' || e[1] == net || e[1] in here),
		(e) => ({ id: e[0], ...(e[1] != '' && e[1] != net ? { to: e[1] } : {}), key: e[2] }));
}

export {
	NETS, MAX, FILE_RE, NO_FT,
	is_id, is_key, new_path, parse, format, file_of, groups, group_at, group_file, reason_of, targets, capable,
	vlan_ops, fit, clean_name, add_errors, add_ops, find, revoke_ops, used_files, view,
	pack, valid_pack, unpack
};
