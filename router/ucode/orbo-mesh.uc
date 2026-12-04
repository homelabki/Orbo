// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.mesh` (#250, docs/api.md): what the Wi-Fi daemon and the radios
// can do for fast roaming (802.11r/k/v) and mesh (802.11s).
//
//   status  the installed wpad and its features, and per radio whether the driver can mesh
//
// Pure logic in router/lib/orbo/mesh.uc. Reads only: apk's database, `hostapd -v11r` and
// `wpa_supplicant -vmesh` (OpenWrt's build-feature probes), nl80211 (else `iw phy <phy> info`).

'use strict';

import { readfile, popen, access, lsdir } from 'fs';
import { cursor } from 'uci';
import * as M from 'orbo.mesh';

const ROOT = getenv('ORBO_ROOT') ?? '';
const APK_DB = `${ROOT}/lib/apk/db/installed`;

function handler(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.mesh: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return { error: { kind: 'unknown', message: `${e}` } };
		}
	};
}

/** Exit status of a probe (`<bin> -v<feature>`): true (0), false (1), null without the binary. */
function probe(bin, feature) {
	if (!access(`${ROOT}${bin}`))
		return null;

	const p = popen(`${bin} -v${feature} >/dev/null 2>&1`, 'r');

	if (!p)
		return null;

	p.read('all');

	const rc = p.close();

	return rc == 0 ? true : rc == 1 ? false : null;
}

function wpad() {
	const w = M.wpad_of(M.installed_names(readfile(APK_DB)));
	const f = M.features_of(w, { ft: probe('/usr/sbin/hostapd', '11r'), mesh: probe('/usr/sbin/wpa_supplicant', 'mesh') });
	const out = { ...f };

	if (w) {
		out.package = w.package;
		out.variant = w.variant;
	}

	return out;
}

/** The wiphy of a `wifi-device` section (as orbo-wizard.uc phy_of: `phy`, else under /sys/devices/<path>). */
function phy_of(s) {
	if (type(s?.phy) == 'string')
		return s.phy;

	const m = type(s?.path) == 'string' ? match(s.path, /^([^+]+)(\+([0-9]+))?$/) : null;

	if (!m || index(m[1], '..') >= 0)
		return null;

	return sort(lsdir(`${ROOT}/sys/devices/${m[1]}/ieee80211`) ?? [])[+(m[3] ?? 0)];
}

/** Radios (`wifi-device` sections) with what the driver says about mesh: [{ radio, band, mesh?, mesh_ap? }]. */
function radios(wireless) {
	let wiphys = null;

	try {
		const nl = require('nl80211');

		wiphys = nl.request(nl.const.NL80211_CMD_GET_WIPHY, nl.const.NLM_F_DUMP, { split_wiphy_dump: true });
	}
	catch (e) {
		wiphys = null;
	}

	const out = [];

	for (let name in sort(keys(wireless ?? {}))) {
		const s = wireless[name];

		if (s?.['.type'] != 'wifi-device')
			continue;

		const r = { radio: name };

		if (type(s.band) == 'string')
			r.band = s.band;

		const phy = phy_of(s);
		let caps = null;

		if (type(phy) == 'string' && match(phy, /^[A-Za-z0-9_.-]+$/)) {
			caps = M.mesh_of_wiphy(filter(type(wiphys) == 'array' ? wiphys : [], (w) => w?.wiphy_name == phy));

			if (caps == null) {
				const p = popen(`iw phy ${phy} info 2>/dev/null`, 'r');

				if (p) {
					caps = M.mesh_of_iw(p.read('all'));
					p.close();
				}
			}
		}

		if (caps) {
			r.mesh = caps.mesh;
			r.mesh_ap = caps.mesh_ap;
		}

		push(out, r);
	}

	return out;
}

function m_status() {
	const wireless = cursor().get_all('wireless') ?? {};

	return { wpad: wpad(), radios: radios(wireless), package: M.MESH_PACKAGE };
}

return {
	'orbo.mesh': {
		status: { args: {}, call: handler(m_status) },
	},
};
