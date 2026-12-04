// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of `orbo.mesh` (#250, router/ucode/orbo-mesh.uc): which wpad is installed and what it can
// do (fast roaming 802.11r/k/v, 802.11s mesh), and which radios the driver lets mesh. No I/O; the
// plugin reads apk's database, runs `hostapd -v<feature>` and asks nl80211 (or `iw phy`).
// Installed as /usr/share/ucode/orbo/mesh.uc, imported as 'orbo.mesh'.

'use strict';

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

export {
	MESH_PACKAGE,
	wpad_info,
	wpad_of,
	installed_names,
	features_of,
	combo_allows,
	mesh_of_wiphy,
	mesh_of_iw
};
