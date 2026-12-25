// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Casting and printers across networks (#362): which networks are reflected, avahi's config, the
// libexec script that writes it and the rpcd plugin's status.

'use strict';

import { test, eq, ok, done } from 't';
import * as R from 'orbo.reflector';

for (let k, v in { UBUS_STATUS_OK: 0, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_UNKNOWN_ERROR: 9 })
	global[k] = v;

const iface = (device, proto, more) => ({ '.type': 'interface', device, proto, ...(more ?? {}) });
const zone = (name, network, more) => ({ '.type': 'zone', name, network, ...(more ?? {}) });

function config(nets) {
	return {
		orbo: { mdns: { '.type': 'mdns', reflect: '1', network: nets } },
		network: {
			loopback: iface('lo', 'static'),
			lan: iface('br-lan', 'static'),
			wan: iface('eth1', 'dhcp'),
			wan6: iface('eth1', 'dhcpv6'),
			isp: iface('eth1.35', 'static'),
			modem: iface('eth1', 'static'),
			iot: iface('br-lan.30', 'static'),
			guest: iface('br-lan.40', 'static'),
			bare: iface(null, 'static'),
			vpnc1: iface(null, 'wireguard'),
			apmode: iface('br-lan.50', 'none'),
			off: iface('br-lan.60', 'static', { disabled: '1' }),
		},
		firewall: {
			a: zone('lan', ['lan']),
			b: zone('wan', ['wan', 'wan6']),
			c: zone('isp', 'isp', { masq: '1' }),
			d: zone('iot', 'iot'),
		},
	};
}

const names = (nets, l3) => map(R.networks(config(nets), l3), (n) => n.name);

test('networks: the chosen ones, with their devices', () => {
	eq(R.networks(config(['lan', 'iot'])), [{ name: 'lan', device: 'br-lan' }, { name: 'iot', device: 'br-lan.30' }]);
	eq(names('lan guest'), ['lan', 'guest'], 'a plain option works too');
	eq(R.networks(config(['lan', 'bare']), (n) => `wl-${n}`)[1], { name: 'bare', device: 'wl-bare' }, 'device from netifd');
	eq(names(['lan', 'bare'], () => null), ['lan'], 'no device yet');
});

test('networks: never one that faces the internet', () => {
	eq(names(['lan', 'wan', 'wan6', 'wan2', 'wwan', 'iot']), ['lan', 'iot'], 'by name or zone');
	eq(names(['lan', 'isp']), ['lan'], 'a NAT zone');
	eq(names(['lan', 'modem']), ['lan'], "the uplink's own device");
});

test('networks: only existing networks this router runs', () => {
	eq(names(['lan', 'loopback', 'vpnc1', 'apmode', 'off', 'nope', 'a b', 'lan'], (n) => `x-${n}`), ['lan']);
	eq(R.networks({}, null), []);
	eq(R.networks(config(null), null), []);
});

test('conf: the devices, nothing published, casting and printers only', () => {
	const t = R.conf_text([{ name: 'lan', device: 'br-lan' }, { name: 'iot', device: 'br-lan.30' }], false);

	ok(index(t, '\nallow-interfaces=br-lan,br-lan.30\n') > 0);
	ok(index(t, '\ndisable-publishing=yes\n') > 0);
	ok(index(t, '\nenable-reflector=yes\n') > 0);
	ok(index(t, '_googlecast._tcp.local,_airplay._tcp.local,') > 0);
	ok(index(t, '_ipp._tcp.local') > 0);
	ok(index(t, '_http._tcp') < 0, "Orbo's own service type does not cross");
	ok(index(t, 'enable-dbus') < 0, 'the build without D-Bus refuses that key');
	ok(index(R.conf_text([], true), '\nenable-dbus=warn\n') > 0);
});

/* ── libexec/orbo-reflector ──────────────────────────────────────────── */

const here = sourcepath(0, true);

global.ORBO_REFLECTOR_TEST = true;

function router(nets) {
	return { wall: 1, files: {}, exec: {}, links: {}, listings: { '/proc': ['1'] }, uciconf: config(nets) };
}

global.FAKE = router([]);

const cli = loadfile(here + '/../../libexec/orbo-reflector')();

test('script: writes the config, and removes it with fewer than two networks', () => {
	global.FAKE = router(['lan', 'iot']);
	eq(cli.conf(), 0);
	ok(index(global.FAKE.files[R.CONF], 'allow-interfaces=br-lan,br-lan.30\n') > 0);
	eq(cli.conf(), 0, 'again');

	global.FAKE.uciconf.orbo.mdns.network = ['lan', 'wan'];
	eq(cli.conf(), 1);
	eq(global.FAKE.files[R.CONF], null);

	global.FAKE = router(['lan', 'iot']);
	global.FAKE.uciconf.orbo.mdns.reflect = '0';
	eq(cli.conf(), 1, 'off');
	delete global.FAKE.uciconf.orbo.mdns;
	eq(cli.conf(), 1, 'never set');
});

/* ── orbo.reflector status ───────────────────────────────────────────── */

const api = loadfile(here + '/../../ucode/orbo-reflector.uc')()['orbo.reflector'];
const status = () => api.status.call({ args: {}, reply: () => null });

test('status', () => {
	global.FAKE = router(['lan', 'iot']);
	global.FAKE.uciconf.orbo = {};
	eq(status(), { installed: false, enabled: false, running: false, networks: [] });

	global.FAKE = router(['lan', 'iot', 'wan']);
	global.FAKE.exec[R.DAEMON] = true;
	eq(status(), { installed: true, enabled: true, running: false, networks: ['lan', 'iot'] });

	global.FAKE.files[R.CONF] = 'x';
	push(global.FAKE.listings['/proc'], '77');
	global.FAKE.links['/proc/77/exe'] = R.DAEMON;
	eq(status().running, true);

	global.FAKE.uciconf.orbo.mdns.reflect = '0';
	eq(status(), { installed: true, enabled: false, running: false, networks: [] });
});

done();
