// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.mesh (#250): wpad variants and features, radio mesh support from nl80211 and `iw phy`, and the
// plugin's `status` against fake files and commands.

'use strict';

import { test, eq, ok, done } from 't';
import * as M from 'orbo.mesh';

const IW_ATH11K = `Wiphy phy1
	wiphy index: 1
	max # scan SSIDs: 16
	Supported interface modes:
		 * managed
		 * AP
		 * mesh point
	Band 2:
		Capabilities: 0x19ef
	valid interface combinations:
		 * #{ managed } <= 1, #{ AP, mesh point } <= 16,
		   total <= 16, #channels <= 1, STA/AP BI must match
	Supported extended features:
`;

const IW_NOMESH = `Wiphy phy0
	Supported interface modes:
		 * IBSS
		 * managed
		 * AP
		 * AP/VLAN
		 * monitor
	valid interface combinations:
		 * #{ managed } <= 1, #{ AP } <= 4,
		   total <= 5, #channels <= 1
`;

const IW_MESH_ALONE = `Wiphy phy2
	Supported interface modes:
		 * AP
		 * mesh point
	valid interface combinations:
		 * #{ AP } <= 1, #{ mesh point } <= 1,
		   total <= 1, #channels <= 1
`;

test('wpad variants from package names', () => {
	eq(M.wpad_info('wpad-basic-mbedtls'), { package: 'wpad-basic-mbedtls', kind: 'wpad', variant: 'basic' });
	eq(M.wpad_info('wpad-mesh-mbedtls'), { package: 'wpad-mesh-mbedtls', kind: 'wpad', variant: 'mesh' });
	eq(M.wpad_info('wpad-mbedtls'), { package: 'wpad-mbedtls', kind: 'wpad', variant: 'full' });
	eq(M.wpad_info('wpad'), { package: 'wpad', kind: 'wpad', variant: 'full' });
	eq(M.wpad_info('hostapd-basic'), { package: 'hostapd-basic', kind: 'hostapd', variant: 'basic' });
	eq(M.wpad_info('hostapd-common'), null);
	eq(M.wpad_info('wpa-cli'), null);
	eq(M.wpad_of(['hostapd-common', 'wpad-basic-mbedtls', 'libc']).package, 'wpad-basic-mbedtls');
	eq(M.wpad_of(['hostapd-mbedtls', 'wpad-mesh-mbedtls']).package, 'wpad-mesh-mbedtls', 'wpad before hostapd');
	eq(M.wpad_of(['libc']), null);
});

test('installed names from the apk database', () => {
	eq(M.installed_names('C:Q1x\nP:wpad-basic-mbedtls\nV:2025\n\nP:orbo\nV:1\n'), ['wpad-basic-mbedtls', 'orbo']);
	eq(M.installed_names(null), []);
});

test('features: basic has 802.11r and k, not v or mesh; mesh and full have all', () => {
	eq(M.features_of(M.wpad_info('wpad-basic-mbedtls'), { ft: true, mesh: false }), { ft: true, rrm: true, wnm: false, mesh: false });
	eq(M.features_of(M.wpad_info('wpad-basic-mbedtls'), {}), { ft: true, rrm: true, wnm: false, mesh: false }, 'without probes');
	eq(M.features_of(M.wpad_info('wpad-mesh-mbedtls'), { ft: true, mesh: true }), { ft: true, rrm: true, wnm: true, mesh: true });
	eq(M.features_of(M.wpad_info('wpad-mbedtls'), {}), { ft: true, rrm: true, wnm: true, mesh: true });
	eq(M.features_of(M.wpad_info('hostapd-mbedtls'), {}), { ft: true, rrm: true, wnm: true, mesh: false }, 'no supplicant');
	eq(M.features_of(M.wpad_info('wpad-mini'), {}).ft, false);
	eq(M.features_of(null, null), { ft: false, rrm: false, wnm: false, mesh: false });
});

test('mesh support from nl80211 wiphy messages (split dump)', () => {
	const msgs = [
		{ wiphy_name: 'phy1', supported_iftypes: { managed: true, ap: true, mesh_point: true } },
		{ wiphy_name: 'phy1', interface_combinations: [{ limits: [{ types: { managed: true }, max: 1 }, { types: { ap: true, mesh_point: true }, max: 16 }], maxnum: 16 }] },
		{ wiphy_name: 'phy1' },
	];

	eq(M.mesh_of_wiphy(msgs), { mesh: true, mesh_ap: true });
	eq(M.mesh_of_wiphy([{ supported_iftypes: { managed: true, ap: true } }]), { mesh: false, mesh_ap: false });
	eq(M.mesh_of_wiphy([{ supported_iftypes: { ap: true, mesh_point: true } }]), { mesh: true, mesh_ap: false }, 'one interface at a time');
	eq(M.mesh_of_wiphy([{ wiphy_name: 'phy1' }]), null);
	eq(M.mesh_of_wiphy(null), null);
});

test('mesh support from iw phy info', () => {
	eq(M.mesh_of_iw(IW_ATH11K), { mesh: true, mesh_ap: true });
	eq(M.mesh_of_iw(IW_NOMESH), { mesh: false, mesh_ap: false });
	eq(M.mesh_of_iw(IW_MESH_ALONE), { mesh: true, mesh_ap: false });
	eq(M.mesh_of_iw('command failed: No such device'), null);
	eq(M.mesh_of_iw(null), null);
});

/* ── the plugin ──────────────────────────────────────────────────────── */

const dir = sourcepath(0, true) + '/../../ucode/';

function fake() {
	global.FAKE = {
		files: {
			'/lib/apk/db/installed': 'P:hostapd-common\nV:1\n\nP:wpad-basic-mbedtls\nV:2025.08.26-r1\n',
			'/usr/sbin/hostapd': '',
			'/usr/sbin/wpa_supplicant': '',
		},
		dirs: {},
		listings: { '/sys/devices/platform/soc/c000000.wifi/ieee80211': ['phy0', 'phy1'] },
		uciconf: {
			wireless: {
				radio0: { '.type': 'wifi-device', band: '2g', path: 'platform/soc/c000000.wifi' },
				radio1: { '.type': 'wifi-device', band: '5g', path: 'platform/soc/c000000.wifi+1' },
				radio2: { '.type': 'wifi-device', band: '6g', phy: 'phy9' },
				default_radio0: { '.type': 'wifi-iface', device: 'radio0', mode: 'ap' },
			},
		},
		popen: (cmd) => {
			if (cmd == '/usr/sbin/hostapd -v11r >/dev/null 2>&1')
				return { out: '', rc: 0 };

			if (cmd == '/usr/sbin/wpa_supplicant -vmesh >/dev/null 2>&1')
				return { out: '', rc: 1 };

			if (cmd == 'iw phy phy0 info 2>/dev/null')
				return { out: IW_NOMESH, rc: 0 };

			if (cmd == 'iw phy phy1 info 2>/dev/null')
				return { out: IW_ATH11K, rc: 0 };

			return { out: '', rc: 1 };
		},
	};
}

fake();

const api = loadfile(dir + 'orbo-mesh.uc')()['orbo.mesh'];

function call(method, args) {
	return api[method].call({ args: args ?? {} });
}

test('status: the stock wpad and the radios', () => {
	fake();

	const s = call('status');

	eq(s.wpad, { ft: true, rrm: true, wnm: false, mesh: false, package: 'wpad-basic-mbedtls', variant: 'basic' });
	eq(s.package, 'wpad-mesh-mbedtls');
	eq(s.radios, [
		{ radio: 'radio0', band: '2g', mesh: false, mesh_ap: false },
		{ radio: 'radio1', band: '5g', mesh: true, mesh_ap: true },
		{ radio: 'radio2', band: '6g' },
	]);
});

test('status: wpad-mesh installed', () => {
	fake();
	global.FAKE.files['/lib/apk/db/installed'] = 'P:wpad-mesh-mbedtls\nV:1\n';
	global.FAKE.popen = (cmd) => ({ out: '', rc: index(cmd, ' -v') > 0 ? 0 : 1 });

	const s = call('status');

	eq(s.wpad, { ft: true, rrm: true, wnm: true, mesh: true, package: 'wpad-mesh-mbedtls', variant: 'mesh' });
	ok(length(filter(s.radios, (r) => r.mesh != null)) == 0, 'iw failed: nothing said about mesh');
});

test('status: no wpad at all', () => {
	fake();
	global.FAKE.files = {};
	global.FAKE.uciconf = {};

	eq(call('status'), { wpad: { ft: false, rrm: false, wnm: false, mesh: false }, radios: [], package: 'wpad-mesh-mbedtls' });
});

done();
