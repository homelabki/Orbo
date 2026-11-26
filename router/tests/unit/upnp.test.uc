// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.upnp (#51): miniupnpd lease file parsing and settings.

'use strict';

import { test, eq, done } from 't';
import * as U from 'orbo.upnp';

const T0 = 1795350000;

test('parses the 2.x lease format, description with colons', () => {
	eq(U.parse_leases(
		`UDP:3074:192.168.1.38:3074:${T0 + 3600}:Xbox:Live\n` +
		'tcp:3075:192.168.1.38:3075:0:Xbox\n', T0), [
		{ proto: 'UDP', ext_port: 3074, ip: '192.168.1.38', port: 3074, description: 'Xbox:Live', expires: T0 + 3600 },
		{ proto: 'TCP', ext_port: 3075, ip: '192.168.1.38', port: 3075, description: 'Xbox' },
	]);
});

test('parses the old format without an expiry', () => {
	eq(U.parse_leases('TCP:8080:192.168.1.20:80:Web cam\n'), [
		{ proto: 'TCP', ext_port: 8080, ip: '192.168.1.20', port: 80, description: 'Web cam' },
	]);
});

test('skips expired, malformed and foreign lines', () => {
	eq(U.parse_leases(join('\n', [
		`UDP:1:192.168.1.2:1:${T0 - 1}:old`,
		'ICMP:1:192.168.1.2:1:0:x',
		'TCP:0:192.168.1.2:1:0:x',
		'TCP:70000:192.168.1.2:1:0:x',
		'TCP:80:fe80::1:80:0:x',
		'TCP:80:192.168.1.256:80:0:x',
		'garbage',
		'',
	]), T0), []);
	eq(U.parse_leases(null), []);
});

test('caps the list and the descriptions', () => {
	let text = '';

	for (let i = 1; i <= 300; i++)
		text += `TCP:${i}:192.168.1.2:${i}:0:d\n`;

	eq(length(U.parse_leases(text)), U.MAX_MAPPINGS);
	eq(length(U.parse_leases(`TCP:1:192.168.1.2:1:0:${join('', map(split(sprintf('%100s', ''), ''), () => 'a'))}`)[0].description), 64);
});

test('settings', () => {
	eq(U.settings(null), { section: null, enabled: false, lease_file: U.LEASE_FILE });
	eq(U.settings({ '.name': 'config', enabled: '1', upnp_lease_file: '/tmp/upnp.leases' }),
		{ section: 'config', enabled: true, lease_file: '/tmp/upnp.leases' });
	eq(U.settings({ '.name': 'config', enabled: '0', upnp_lease_file: 'rel; rm -rf /' }).lease_file, U.LEASE_FILE);
});

done();
