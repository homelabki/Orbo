// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.mesh (#250): wpad variants and features, radio mesh support from nl80211 and `iw phy`, and the
// plugin's `status` against fake files and commands.

'use strict';

import { test, eq, ok, done } from 't';
import * as M from 'orbo.mesh';
import * as U from 'orbo.uciops';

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

/* ── roles: the op generators ────────────────────────────────────────── */


function home() {
	return {
		network: {
			lan: { '.type': 'interface', '.name': 'lan', device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1/24' },
			guest: { '.type': 'interface', '.name': 'guest', device: 'br-guest', proto: 'static', ipaddr: '192.168.40.1/24' },
		},
		dhcp: { lan: { '.type': 'dhcp', '.name': 'lan', interface: 'lan', dhcpv4: 'server', dhcpv6: 'server', ra: 'server' } },
		wireless: {
			radio0: { '.type': 'wifi-device', '.name': 'radio0', '.index': 0, band: '2g', channel: '6', htmode: 'HE20' },
			radio1: { '.type': 'wifi-device', '.name': 'radio1', '.index': 1, band: '5g', channel: 'auto', htmode: 'HE160' },
			home_2g: { '.type': 'wifi-iface', '.name': 'home_2g', '.index': 2, device: 'radio0', mode: 'ap', network: 'lan', ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319' },
			home_5g: { '.type': 'wifi-iface', '.name': 'home_5g', '.index': 3, device: 'radio1', mode: 'ap', network: 'lan', ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319' },
			guest_2g: { '.type': 'wifi-iface', '.name': 'guest_2g', '.index': 4, device: 'radio0', mode: 'ap', network: 'guest', ssid: 'Orbo-Guest', encryption: 'psk2', key: 'sunny-guest-2026' },
		},
		orbo: { main: { '.type': 'orbo', '.name': 'main' } },
		system: { cfg01: { '.type': 'system', '.name': 'cfg01', hostname: 'Orbo-Home' } },
	};
}

/** The config after `ops` (sets, adds, deletes by name). */
function after(cfg, ops) {
	const c = json(sprintf('%J', cfg));

	for (let o in ops) {
		c[o.config] ??= {};

		if (o.op == 'delete')
			delete c[o.config][o.section];
		else if (o.op == 'add')
			c[o.config][o.name] = { '.type': o.type, '.name': o.name, ...o.values };
		else
			for (let k, v in o.values) {
				if (v == '' || (type(v) == 'array' && !length(v)))
					delete c[o.config][o.section][k];
				else
					c[o.config][o.section][k] = v;
			}
	}

	return c;
}

const FULL = { ft: true, rrm: true, wnm: true, mesh: true };
const CAPS = [{ radio: 'radio0', band: '2g', mesh: true, mesh_ap: true }, { radio: 'radio1', band: '5g', mesh: true, mesh_ap: true }];

test('channels and widths of the backhaul', () => {
	eq(M.backhaul_channel({ band: '5g', channel: '44', htmode: 'HE80' }), { channel: 44, width: 80 });
	eq(M.backhaul_channel({ band: '5g', channel: 'auto', htmode: 'HE160' }), { channel: 36, width: 80 });
	eq(M.backhaul_channel({ band: '5g', channel: '100', htmode: 'VHT80' }), { channel: 36, width: 80 }, 'radar channel');
	eq(M.backhaul_channel({ band: '2g', channel: '11', htmode: 'HT40' }), { channel: 11, width: 20 });
	eq(M.htmode_for('HE160', '5g', 80), 'HE80');
	eq(M.htmode_for('HT20', '5g', 80), 'HT40');
	eq(M.htmode_for(null, '2g', 20), 'HT20');
});

test('host errors: wpad, radio, driver, role', () => {
	const c = home();

	eq(M.host_errors(c, { enabled: true, radio: 'radio1' }, { wpad: FULL, radios: CAPS }), null);
	eq(M.host_errors(c, { enabled: true, radio: 'radio1' }, { wpad: { mesh: false }, radios: CAPS }), { package: 'not-found' });
	eq(M.host_errors(c, { enabled: true }, { wpad: FULL }), { radio: 'required' });
	eq(M.host_errors(c, { enabled: true, radio: 'radio9' }, { wpad: FULL }), { radio: 'not-found' });
	eq(M.host_errors(c, { enabled: true, radio: 'radio1' }, { wpad: FULL, radios: [{ radio: 'radio1', mesh: true, mesh_ap: false }] }), { radio: 'not-supported' });
	eq(M.host_errors(c, { enabled: 'yes' }, {}), { enabled: 'bad-value' });
	eq(M.host_errors(c, { enabled: false }, {}), null);

	c.orbo.mesh = { '.type': 'mesh', role: 'satellite' };
	eq(M.host_errors(c, { enabled: true, radio: 'radio1' }, { wpad: FULL, radios: CAPS }), { role: 'not-allowed' });
});

test('host on: the backhaul on a fixed channel, roaming on Home; off puts the channel back', () => {
	const c = home();
	const b = U.builder(c);

	M.host_ops(b, true, { radio: 'radio1', mesh_id: 'orbo-1a2b3c4d', key: 'secret-mesh-key-0123', wnm: true });

	const on = after(c, b.ops());

	eq(M.role_of(on), 'main');
	eq(on.wireless.orbo_mesh, { '.type': 'wifi-iface', '.name': 'orbo_mesh', device: 'radio1', mode: 'mesh', mesh_id: 'orbo-1a2b3c4d', encryption: 'sae', key: on.wireless.orbo_mesh.key, network: 'lan', mesh_fwding: '1' });
	eq([on.wireless.radio1.channel, on.wireless.radio1.htmode], ['36', 'HE80']);
	eq(on.orbo.mesh.channel, 'auto', 'saved');
	eq(on.orbo.mesh.htmode, 'HE160', 'saved');
	eq([on.wireless.home_5g.ieee80211r, on.wireless.home_5g.ft_over_ds, on.wireless.home_5g.ieee80211k, on.wireless.home_5g.bss_transition], ['1', '0', '1', '1']);
	eq(on.wireless.guest_2g.ieee80211r, null, 'guest untouched');

	// Again: nothing to do (the key and mesh id are kept).
	const b2 = U.builder(on);

	M.host_ops(b2, true, { radio: 'radio1', mesh_id: 'other', key: 'other-key-123456', wnm: true });
	eq(b2.ops(), []);

	const p = M.pair_of(on);

	eq([p.id, p.b, p.c, p.w, p.s, p.e, p.p, p.l, p.h], ['orbo-1a2b3c4d', '5g', 36, 80, 'Orbo-Home', 'sae-mixed', 'maple-harbor-7319', '192.168.1.1/24', 'Orbo-Home']);
	eq(M.decode_code(M.encode_code(p)), p, 'the code round-trips');

	const b3 = U.builder(on);

	M.host_ops(b3, false);

	const off = after(on, b3.ops());

	eq(M.role_of(off), 'off');
	eq(off.wireless.orbo_mesh, null);
	eq([off.wireless.radio1.channel, off.wireless.radio1.htmode], ['auto', 'HE160']);

	const b4 = U.builder(home());

	M.host_ops(b4, false);
	eq(b4.ops(), [], 'off on a router without mesh');
});

test('host: moving the backhaul to the other radio gives the first its channel back', () => {
	const c = home();
	let b = U.builder(c);

	M.host_ops(b, true, { radio: 'radio1', mesh_id: 'orbo-1', key: 'secret-mesh-key-0123', wnm: false });

	const on = after(c, b.ops());

	b = U.builder(on);
	M.host_ops(b, true, { radio: 'radio0', wnm: false });

	const moved = after(on, b.ops());

	eq(moved.wireless.orbo_mesh.device, 'radio0');
	eq([moved.wireless.radio1.channel, moved.wireless.radio1.htmode], ['auto', 'HE160']);
	eq([moved.wireless.radio0.channel, moved.wireless.radio0.htmode], ['6', 'HE20']);
	eq(moved.orbo.mesh.radio, 'radio0');
	eq(moved.wireless.home_2g.bss_transition, null, 'no 802.11v without it');
});

test('pairing codes: bad ones are refused', () => {
	const p = { v: 1, id: 'orbo-1', k: 'secret-mesh-key-0123', b: '5g', c: 36, w: 80, s: 'Home', e: 'sae-mixed', p: 'password1' };

	ok(M.decode_code(M.encode_code(p)) != null);
	eq(M.decode_code(`  ${M.encode_code(p)}\n`), p, 'spaces around');
	eq(M.decode_code('hello'), null);
	eq(M.decode_code('ORBO1-!!!'), null);
	eq(M.decode_code(M.encode_code({ ...p, v: 2 })), null);
	eq(M.decode_code(M.encode_code({ ...p, b: '6g' })), null);
	eq(M.decode_code(M.encode_code({ ...p, w: 160 })), null);
	eq(M.decode_code(M.encode_code({ ...p, p: 'short' })), null);
	eq(M.decode_code(M.encode_code({ ...p, id: 'a b' })), null);
	eq(M.decode_code(null), null);
});

function code() {
	return M.encode_code({ v: 1, id: 'orbo-1a2b3c4d', k: 'secret-mesh-key-0123', b: '5g', c: 44, w: 80, s: 'Main-Home', e: 'sae-mixed', p: 'main-password-1', l: '192.168.254.1/24', h: 'Orbo-Main' });
}

test('satellite errors', () => {
	const c = home();
	const f = { wpad: FULL, radios: CAPS };

	eq(M.satellite_errors(c, { enabled: true, code: code(), backhaul: 'wireless' }, f), null);
	eq(M.satellite_errors(c, { enabled: true, code: code(), backhaul: 'wired' }, { wpad: { mesh: false } }), null, 'wired needs no mesh wpad');
	eq(M.satellite_errors(c, { enabled: true, code: code(), backhaul: 'wireless' }, { wpad: { mesh: false } }), { package: 'not-found' });
	eq(M.satellite_errors(c, { enabled: true, code: 'nope', backhaul: 'wired' }, f), { code: 'bad-value' });
	eq(M.satellite_errors(c, { enabled: true, backhaul: 'air' }, f), { code: 'required', backhaul: 'bad-value' });
	eq(M.satellite_errors(c, { enabled: true, code: code(), backhaul: 'wireless' }, { wpad: FULL, radios: [{ radio: 'radio1', mesh: false }] }), { radio: 'not-supported' });
	eq(M.satellite_errors(c, { enabled: true, code: code(), backhaul: 'wired' }, { ...f, bridge: true }), { bridge: 'not-allowed' });

	delete c.wireless.radio1;
	eq(M.satellite_errors(c, { enabled: true, code: code(), backhaul: 'wireless' }, f), { radio: 'not-found' });
});

test('satellite on (wireless): DHCP from the main router, fallback, its Wi-Fi, the backhaul; off restores', () => {
	const c = home();
	const pair = M.decode_code(code());
	let b = U.builder(c);

	M.satellite_ops(b, true, { pair, backhaul: 'wireless', wnm: true, fallback: M.fallback_of(pair) });

	const on = after(c, b.ops());

	eq(M.role_of(on), 'satellite');
	eq(on.network.lan.ipaddr, '10.254.254.1/24', 'fallback outside the main LAN (192.168.254.0/24 here)');
	eq(on.network.satellite, { '.type': 'interface', '.name': 'satellite', device: 'br-lan', proto: 'dhcp' });
	eq([on.dhcp.lan.ignore, on.dhcp.lan.dhcpv4, on.dhcp.lan.ra], ['1', 'disabled', 'disabled']);
	eq([on.wireless.home_5g.ssid, on.wireless.home_5g.key, on.wireless.home_5g.encryption, on.wireless.home_5g.ieee80211r], ['Main-Home', 'main-password-1', 'sae-mixed', '1']);
	eq(on.wireless.guest_2g.disabled, '1', 'guest stays on the main router');
	eq([on.wireless.radio1.channel, on.wireless.radio1.htmode], ['44', 'HE80']);
	eq([on.wireless.orbo_mesh.device, on.wireless.orbo_mesh.mesh_id, on.wireless.orbo_mesh.key, on.wireless.orbo_mesh.mode], ['radio1', 'orbo-1a2b3c4d', 'secret-mesh-key-0123', 'mesh']);
	eq([on.orbo.mesh.lan_ipaddr, on.orbo.mesh.dhcp_dhcpv4, on.orbo.mesh.aps_off, on.orbo.mesh.radio, on.orbo.mesh.channel], ['192.168.1.1/24', 'server', ['guest_2g'], 'radio1', 'auto']);
	eq(M.decode_code(on.orbo.mesh.code), pair);

	// Again: nothing to do.
	b = U.builder(on);
	M.satellite_ops(b, true, { pair, backhaul: 'wireless', wnm: true, fallback: M.fallback_of(pair) });
	eq(b.ops(), []);

	// Wired: the backhaul goes, the radio gets its channel back.
	b = U.builder(on);
	M.satellite_ops(b, true, { pair, backhaul: 'wired', wnm: true });

	const wired = after(on, b.ops());

	eq(wired.wireless.orbo_mesh, null);
	eq(wired.wireless.radio1.channel, 'auto');
	eq(wired.orbo.mesh.backhaul, 'wired');
	eq(wired.orbo.mesh.radio, null);

	b = U.builder(on);
	M.satellite_ops(b, false);

	const off = after(on, b.ops());

	eq(M.role_of(off), 'off');
	eq(off.network.lan.ipaddr, '192.168.1.1/24');
	eq(off.network.satellite, null);
	eq([off.dhcp.lan.ignore, off.dhcp.lan.dhcpv4, off.dhcp.lan.ra], [null, 'server', 'server']);
	eq(off.wireless.guest_2g.disabled, null);
	eq(off.wireless.orbo_mesh, null);
	eq(off.wireless.radio1.channel, 'auto');
	eq(off.wireless.home_5g.ssid, 'Main-Home', 'the Wi-Fi keeps the main router name');
});

test('satellite: a radio without a Home access point gets one', () => {
	const c = home();

	delete c.wireless.home_5g;

	const pair = M.decode_code(code());
	const b = U.builder(c);

	M.satellite_ops(b, true, { pair, backhaul: 'wired', wnm: false });

	const on = after(c, b.ops());

	eq([on.wireless.lan_5g.device, on.wireless.lan_5g.mode, on.wireless.lan_5g.network, on.wireless.lan_5g.ssid], ['radio1', 'ap', 'lan', 'Main-Home']);
	eq(on.wireless.lan_5g.bss_transition, null);
});


/* ── access point mode (#345) ────────────────────────────────────────── */

test('access point errors: not on the main router of satellites, not in bridge mode', () => {
	const c = home();

	eq(M.ap_errors(c, { enabled: true }, {}), null);
	eq(M.ap_errors(c, { enabled: false }, { bridge: true }), null);
	eq(M.ap_errors(c, { enabled: 'yes' }, {}), { enabled: 'bad-value' });
	eq(M.ap_errors(c, { enabled: true }, { bridge: true }), { bridge: 'not-allowed' });

	c.orbo.mesh = { '.type': 'mesh', '.name': 'mesh', role: 'main' };
	eq(M.ap_errors(c, { enabled: true }, {}), { role: 'not-allowed' });

	c.orbo.mesh.role = 'ap';
	eq(M.role_of(c), 'ap');
	eq(M.is_client(c), true);
	eq(M.host_errors(c, { enabled: true, radio: 'radio1' }, { wpad: FULL, radios: CAPS }), { role: 'not-allowed' }, 'an access point hosts no backhaul');
	eq(M.satellite_errors(c, { enabled: true, code: code(), backhaul: 'wired' }, { wpad: FULL, radios: CAPS }), null, 'an access point may become a satellite');
});

test('access point on: DHCP from the upstream router, fallback, its own Wi-Fi with roaming; off restores', () => {
	const c = home();
	let b = U.builder(c);

	M.satellite_ops(b, true, { ap: true, wnm: false });

	const on = after(c, b.ops());

	eq(M.role_of(on), 'ap');
	eq(on.network.lan.ipaddr, '192.168.254.1/24', 'the first fallback');
	eq(on.network.satellite, { '.type': 'interface', '.name': 'satellite', device: 'br-lan', proto: 'dhcp' });
	eq([on.dhcp.lan.ignore, on.dhcp.lan.dhcpv4, on.dhcp.lan.dhcpv6, on.dhcp.lan.ra], ['1', 'disabled', 'disabled', 'disabled']);
	eq([on.wireless.home_5g.ssid, on.wireless.home_5g.key, on.wireless.home_5g.encryption], ['Orbo-Home', 'maple-harbor-7319', 'sae-mixed'], 'its own Home Wi-Fi');
	eq([on.wireless.home_2g.ieee80211r, on.wireless.home_5g.ieee80211r, on.wireless.home_5g.ieee80211k], ['1', '1', '1'], 'fast roaming');
	eq(on.wireless.home_5g.bss_transition, null, 'no 802.11v without the full wpad');
	eq(on.wireless.guest_2g.disabled, '1', 'guest off');
	eq(on.wireless.orbo_mesh, null);
	eq([on.wireless.radio1.channel, on.wireless.radio1.htmode], ['auto', 'HE160'], 'radios untouched');
	eq([on.orbo.mesh.lan_ipaddr, on.orbo.mesh.dhcp_dhcpv4, on.orbo.mesh.aps_off, on.orbo.mesh.backhaul, on.orbo.mesh.code], ['192.168.1.1/24', 'server', ['guest_2g'], 'wired', null]);

	// Again: nothing to do.
	b = U.builder(on);
	M.satellite_ops(b, true, { ap: true, wnm: false });
	eq(b.ops(), []);

	// The wizard names the Home access points (`home_aps`, with their encryption).
	b = U.builder(c);
	M.satellite_ops(b, true, { ap: true, wnm: true, home_aps: [{ name: 'home_5g', band: '5g', encryption: 'psk2' }] });

	const wz = after(c, b.ops());

	eq([wz.wireless.home_5g.ieee80211r, wz.wireless.home_5g.ft_psk_generate_local, wz.wireless.home_5g.bss_transition], ['1', '1', '1']);
	eq(wz.wireless.home_2g.ieee80211r, null, 'only the named ones');

	b = U.builder(on);
	M.satellite_ops(b, false);

	const off = after(on, b.ops());

	eq(M.role_of(off), 'off');
	eq(off.network.lan.ipaddr, '192.168.1.1/24');
	eq(off.network.satellite, null);
	eq([off.dhcp.lan.ignore, off.dhcp.lan.dhcpv4, off.dhcp.lan.ra], [null, 'server', 'server']);
	eq(off.wireless.guest_2g.disabled, null);
	eq(off.orbo.mesh, null);
	eq(off.wireless.home_5g.ssid, 'Orbo-Home');
});

test('satellite to access point and back keeps what router mode saved', () => {
	const c = home();
	const pair = M.decode_code(code());
	let b = U.builder(c);

	M.satellite_ops(b, true, { pair, backhaul: 'wireless', wnm: true, fallback: M.fallback_of(pair) });

	const sat = after(c, b.ops());

	b = U.builder(sat);
	M.satellite_ops(b, true, { ap: true, wnm: true });

	const ap = after(sat, b.ops());

	eq(M.role_of(ap), 'ap');
	eq([ap.orbo.mesh.lan_ipaddr, ap.orbo.mesh.aps_off, ap.orbo.mesh.code, ap.orbo.mesh.radio], ['192.168.1.1/24', ['guest_2g'], null, null]);
	eq(ap.wireless.orbo_mesh, null, 'no backhaul');
	eq(ap.wireless.radio1.channel, 'auto', 'the backhaul radio gets its channel back');
	eq(ap.network.lan.ipaddr, '192.168.254.1/24', 'the first fallback (no main router LAN to avoid)');

	b = U.builder(ap);
	M.satellite_ops(b, true, { pair, backhaul: 'wired', wnm: true });

	const back = after(ap, b.ops());

	eq(M.role_of(back), 'satellite');
	eq(back.orbo.mesh.lan_ipaddr, '192.168.1.1/24');
	eq(M.decode_code(back.orbo.mesh.code), pair);

	b = U.builder(ap);
	M.satellite_ops(b, false);
	eq(after(ap, b.ops()).network.lan.ipaddr, '192.168.1.1/24');
});


/* ── peers (network map) ─────────────────────────────────────────────── */

const STATIONS = `Station 94:83:c4:12:34:56 (on phy1-mesh0)
	inactive time:	30 ms
	rx bytes:	1234567
	signal:  	-58 [-60, -61] dBm
	signal avg:	-59 [-61, -62] dBm
	tx bitrate:	866.7 MBit/s VHT-MCS 9 80MHz short GI VHT-NSS 2
	rx bitrate:	780.0 MBit/s VHT-MCS 8 80MHz short GI VHT-NSS 2
	expected throughput:	520.312Mbps
	mesh llid:	1234
	mesh plink:	ESTAB
	connected time:	3600 seconds
Station 94:83:c4:ab:cd:ef (on phy1-mesh0)
	inactive time:	2000 ms
	signal:  	-80 dBm
	tx bitrate:	6.0 MBit/s
	mesh plink:	LISTEN
`;

const MPATHS = `DEST ADDR         NEXT HOP          IFACE	SN	METRIC	QLEN	EXPTIME		DTIM	DRET	FLAGS	HOP_COUNT	PATH_CHANGE
94:83:c4:12:34:56 94:83:c4:12:34:56 phy1-mesh0	12	170	0	3000	100	0	0x15	1	1
94:83:c4:99:88:77 94:83:c4:12:34:56 phy1-mesh0	5	600	0	2000	100	0	0x15	2	1
`;

test('mesh peers from iw station dump and mpath dump', () => {
	const st = M.parse_stations(STATIONS);

	eq(st[0], { mac: '94:83:C4:12:34:56', inactive: 30, signal: -58, tx_rate: 866.7, rx_rate: 780.0, expected: 520.312, plink: 'ESTAB', connected: 3600 });
	eq([st[1].mac, st[1].plink, st[1].rx_rate], ['94:83:C4:AB:CD:EF', 'LISTEN', null]);
	eq(M.parse_mpaths(MPATHS), [
		{ dest: '94:83:C4:12:34:56', next_hop: '94:83:C4:12:34:56', metric: 170, hops: 1 },
		{ dest: '94:83:C4:99:88:77', next_hop: '94:83:C4:12:34:56', metric: 600, hops: 2 },
	]);

	const p = M.peers_of(st, M.parse_mpaths(MPATHS));

	eq(map(p, (x) => [x.mac, x.hops, x.via]), [['94:83:C4:12:34:56', 1, null], ['94:83:C4:99:88:77', 2, '94:83:C4:12:34:56']], 'the listening one is not a peer yet');
	eq(M.peers_of(M.parse_stations(''), M.parse_mpaths(null)), []);
});

/* ── Guest and Smart home on a wired satellite (#353) ────────────────── */

/** home() as a main router whose LAN ports carry Guest. */
function sharing() {
	const c = home();

	c.network.br = { '.type': 'device', '.name': 'br', name: 'br-lan', type: 'bridge', ports: ['lan1', 'lan2'] };
	c.network.v1 = { '.type': 'bridge-vlan', '.name': 'v1', device: 'br-lan', vlan: '1', ports: ['lan1:u*', 'lan2:u*'] };
	c.network.v40 = { '.type': 'bridge-vlan', '.name': 'v40', device: 'br-lan', vlan: '40', ports: ['lan1:t', 'lan2:t'] };
	c.network.lan.device = 'br-lan.1';
	c.network.guest.device = 'br-lan.40';
	c.orbo.mesh = { '.type': 'mesh', '.name': 'mesh', role: 'main', radio: 'radio1' };
	c.wireless.radio1.channel = '44';
	c.wireless.radio1.htmode = 'HE80';
	c.wireless.orbo_mesh = { '.type': 'wifi-iface', '.name': 'orbo_mesh', device: 'radio1', mode: 'mesh', mesh_id: 'orbo-1a2b3c4d', encryption: 'sae', key: 'secret-mesh-key-0123', network: 'lan' };
	return c;
}

test('pairing code: the side networks only when every LAN port carries them', () => {
	const c = sharing();

	eq(M.pair_of(c).n, { guest: { b: ['2g'], s: 'Orbo-Guest', e: 'psk2', p: 'sunny-guest-2026' } });
	eq(M.decode_code(M.encode_code(M.pair_of(c))), M.pair_of(c), 'round trip');

	c.wireless.guest_2g.encryption = 'none';
	delete c.wireless.guest_2g.key;
	eq(M.pair_of(c).n, { guest: { b: ['2g'], s: 'Orbo-Guest', e: 'none' } }, 'open network');
	ok(M.decode_code(M.encode_code(M.pair_of(c))) != null, 'readable');

	c.wireless.guest_2g.disabled = '1';
	eq(M.pair_of(c).n, null, 'off on the main router');
	delete c.wireless.guest_2g.disabled;

	c.network.v40.ports = ['lan1:t'];
	eq(M.pair_of(c).n, null, 'one LAN port does not carry it');

	const p = M.pair_of(sharing());

	for (let n in [{ lan: p.n.guest }, { guest: { ...p.n.guest, b: [] } }, { guest: { ...p.n.guest, p: 'short' } }, { guest: 'x' }, [], 'x'])
		eq(M.decode_code(M.encode_code({ ...p, n })), null, sprintf('refused: %J', n));
});

test('satellite on a cable serves Guest from the code; not over the mesh link; off restores', () => {
	const pair = M.pair_of(sharing());
	const c = home();

	c.network.br = { '.type': 'device', '.name': 'br', name: 'br-lan', type: 'bridge', ports: ['lan1', 'wan'] };
	c.wireless.guest_2g.ssid = 'Old-Guest';

	let b = U.builder(c);

	M.satellite_ops(b, true, { pair, backhaul: 'wired', wnm: false });

	const on = after(c, b.ops());

	eq([on.network.lan.device, on.network.satellite.device], ['br-lan.1', 'br-lan.1']);
	eq([on.network.guest.device, on.network.guest.proto, on.network.guest.ipaddr], ['br-lan.40', 'none', null]);
	eq(on.network.orbo_vlan_guest.ports, ['lan1:t', 'wan:t']);
	eq([on.wireless.guest_2g.ssid, on.wireless.guest_2g.key, on.wireless.guest_2g.disabled, on.wireless.guest_2g.ieee80211r], ['Orbo-Guest', 'sunny-guest-2026', null, '1']);
	eq(on.wireless.guest_5g, null, "only on the main router's bands");
	eq(on.orbo.mesh.side, ['guest']);

	b = U.builder(on);
	M.satellite_ops(b, true, { pair, backhaul: 'wired', wnm: false });
	eq(b.ops(), [], 'again: nothing to do');

	b = U.builder(on);
	M.satellite_ops(b, false);

	const off = after(on, b.ops());

	eq([off.network.guest.proto, off.network.guest.ipaddr, off.network.orbo_vlan_guest.ports], ['static', '192.168.40.1/24', null]);

	b = U.builder(c);
	M.satellite_ops(b, true, { pair, backhaul: 'wireless', wnm: true });

	const air = after(c, b.ops());

	eq([air.wireless.guest_2g.disabled, air.network.guest.proto, air.orbo.mesh.side], ['1', 'static', null], 'off over the mesh link');
});

/* ── Guest and Smart home over the mesh link (#367) ──────────────────── */

const vx_guest = { '.type': 'interface', '.name': 'orbo_vx_guest', proto: 'vxlan6', peer6addr: 'ff12::4f72:626f', tunlink: 'lan', port: '4789', mtu: '1430', vid: '40' };

/** home() with a pool and a zone for Guest. */
function hosting() {
	const c = home();

	c.dhcp.orbo_guest = { '.type': 'dhcp', '.name': 'orbo_guest', interface: 'guest', dhcp_option: ['42,192.168.40.1'] };
	c.firewall = { orbo_guest: { '.type': 'zone', '.name': 'orbo_guest', name: 'guest', network: ['guest'], input: 'REJECT' } };
	return c;
}

const HOST = { radio: 'radio1', mesh_id: 'orbo-1a2b3c4d', key: 'secret-mesh-key-0123', wnm: true };

function host(c, on, side) {
	const b = U.builder(c);

	M.host_ops(b, on, { ...HOST, side });
	return after(c, b.ops());
}

test('main router: Guest over the mesh link on, off, and off with mesh; nothing without asking', () => {
	const c = hosting();
	const plain = host(c, true, null);

	eq([plain.network, plain.firewall, plain.dhcp], [c.network, c.firewall, c.dhcp], 'mesh alone changes no network');
	eq(M.pair_of(plain).m, null);

	const on = host(plain, true, true);

	eq(on.network.orbo_vx_guest, vx_guest);
	eq(on.network.guest, c.network.guest, 'the network keeps its address and bridge');
	eq([on.network.orbo_br_guest.name, on.network.orbo_br_guest.ports], ['br-guest', ['orbo_vx_guest']]);
	eq(on.dhcp.orbo_guest.dhcp_option, ['42,192.168.40.1', '26,1430']);
	eq(on.firewall.orbo_guest.mtu_fix, '1');
	eq(M.pair_of(on).m, { guest: { b: ['2g'], s: 'Orbo-Guest', e: 'psk2', p: 'sunny-guest-2026' } });
	eq(M.pair_of(on).n, null, 'not on the cable');
	eq(M.decode_code(M.encode_code(M.pair_of(on))), M.pair_of(on), 'round trip');

	for (let side in [true, null]) {
		const b = U.builder(on);

		M.host_ops(b, true, { ...HOST, side });
		eq(b.ops(), [], 'again: nothing to do');
	}

	for (let off in [host(on, true, false), host(on, false, null)]) {
		eq([off.network.orbo_vx_guest, off.network.orbo_br_guest.ports], [null, null]);
		eq([off.dhcp.orbo_guest.dhcp_option, off.firewall.orbo_guest.mtu_fix], [['42,192.168.40.1'], null]);
	}

	c.firewall.orbo_guest.mtu_fix = '1';
	eq(host(host(c, true, true), true, false).firewall.orbo_guest.mtu_fix, '1', "the user's own is kept");
});

test('main router: a network on its VLAN gets a bridge of its own, and goes back; the cable keeps it', () => {
	const c = sharing(), on = host(c, true, true);

	eq(on.network.guest.device, 'br-guest');
	eq(on.network.orbo_br_guest.ports, ['br-lan.40', 'orbo_vx_guest']);
	eq(on.network.v40, c.network.v40);

	const p = M.pair_of(on);

	eq([p.n.guest.s, p.m], ['Orbo-Guest', { guest: true }], 'both, the passwords once');
	eq(M.decode_code(M.encode_code(p)), p);

	const off = host(on, true, false);

	eq(off.network, c.network);

	for (let m in [{ guest: true, iot: true }, { lan: p.n.guest }, { guest: false }, { guest: 'x' }, 'x'])
		eq(M.decode_code(M.encode_code({ ...p, m })), null, sprintf('refused: %J', m));
});

test('setHost and setSatellite errors: the VXLAN package, a network to carry', () => {
	const c = hosting(), facts = { wpad: FULL, radios: CAPS };
	const args = { enabled: true, radio: 'radio1', side: true };

	eq(M.host_errors(c, args, { ...facts, vxlan: true }), null);
	eq(M.host_errors(c, args, facts), { vxlan: 'not-found' });
	eq(M.host_errors(c, { ...args, side: 'yes' }, facts), { side: 'bad-value' });
	delete c.network.guest;
	eq(M.host_errors(c, args, { ...facts, vxlan: true }), { side: 'not-found' });

	const over = M.encode_code(M.pair_of(host(hosting(), true, true)));

	eq(M.satellite_errors(home(), { enabled: true, code: over, backhaul: 'wireless' }, facts), { vxlan: 'not-found' });
	eq(M.satellite_errors(home(), { enabled: true, code: over, backhaul: 'wireless' }, { ...facts, vxlan: true }), null);
	eq(M.satellite_errors(home(), { enabled: true, code: over, backhaul: 'wired' }, facts), null, 'not on a cable');
	eq(M.satellite_errors(home(), { enabled: true, code: code(), backhaul: 'wireless' }, facts), null, 'not with a plain code');
});

test('satellite on the mesh link serves Guest without an address; cable and back; off restores', () => {
	const pair = M.decode_code(M.encode_code(M.pair_of(host(hosting(), true, true))));
	const both = M.pair_of(host(sharing(), true, true));

	for (let device in ['br-guest', 'br-lan.40']) {
		const c = hosting();

		c.network.br = { '.type': 'device', '.name': 'br', name: 'br-lan', type: 'bridge', ports: ['lan1', 'wan'] };
		c.network.guest.device = device;
		c.wireless.guest_2g.ssid = 'Old-Guest';

		const sat = (cfg, on, p, backhaul) => {
			const b = U.builder(cfg);

			M.satellite_ops(b, on, { pair: p, backhaul, wnm: true });
			return after(cfg, b.ops());
		};
		const on = sat(c, true, pair, 'wireless');

		eq(on.network.orbo_vx_guest, vx_guest);
		eq(on.network.orbo_br_guest.ports, ['orbo_vx_guest'], 'never the VLAN too: a cable would make a loop');
		eq([on.network.guest.device, on.network.guest.proto, on.network.guest.ipaddr], ['br-guest', 'none', null]);
		eq(on.dhcp.orbo_guest.ignore, '1');
		eq([on.network.lan.device, on.orbo.mesh.side], ['br-lan', ['guest']], 'no VLAN filtering');
		eq([on.wireless.guest_2g.ssid, on.wireless.guest_2g.disabled], ['Orbo-Guest', null]);
		eq(sat(on, true, pair, 'wireless'), on, 'again: the same');

		const wired = sat(on, true, both, 'wired');

		eq([wired.network.orbo_vx_guest, wired.network.orbo_br_guest, wired.network.guest.device], [null, null, 'br-lan.40'], 'one path only');
		eq(wired.network.orbo_vlan_guest.ports, ['lan1:t', 'wan:t']);

		const air = sat(wired, true, both, 'wireless');

		eq([air.network.guest.device, air.network.orbo_br_guest.ports, air.network.orbo_vlan_guest.ports], ['br-guest', ['orbo_vx_guest'], null]);

		const off = sat(on, false);

		eq([off.network.guest.device, off.network.guest.proto, off.network.guest.ipaddr], [device, 'static', '192.168.40.1/24']);
		eq([off.network.orbo_vx_guest, off.dhcp.orbo_guest.ignore, off.orbo.mesh], [null, null, null]);
	}
});

done();
