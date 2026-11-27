// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// apps (#78): the local-only netifyd.conf, app names, the export → per-app bytes, accumulation,
// day rollover, caps and the status view.

'use strict';

import { test, eq, ok, done } from 't';
import * as A from 'orbo.apps';

const T0 = 1795350000;

/** netifyd 4.4.7's shipped /etc/netifyd.conf. */
const STOCK = `# Netify Agent configuration
[netifyd]
enable_sink = no

[socket]
listen_path[0] = /var/run/netifyd/netifyd.sock

[protocols]
all=include
`;

test('Orbo\'s conf is local only, the stock one is not', () => {
	const c = A.parse_ini(A.conf_text());

	eq(c.netifyd, { enable_sink: 'no', export_json: 'yes', update_interval: '60', ssl_verify: 'yes' });
	eq(c.netify_api, { enable_updates: 'no', url_api: '' });
	eq(c.socket, { 'listen_path[0]': '/var/run/netifyd/netifyd.sock' });
	eq(c.protocols, { all: 'include' });
	ok(index(A.conf_text(), '# Written by Orbo') == 0, 'header');
	ok(A.local_only(A.conf_text()), 'ours');
	ok(!A.local_only(STOCK), 'stock: signature updates are on by default');
	ok(!A.local_only(null), 'missing file');
});

test('local_only catches the sink, updates, a TCP socket and plugins', () => {
	const base = A.conf_text();

	ok(!A.local_only(replace(base, 'enable_sink = no', 'enable_sink = yes')), 'sink');
	ok(!A.local_only(replace(base, 'enable_updates = no', 'enable_updates = true')), 'updates');
	ok(!A.local_only(replace(base, 'enable_updates = no', 'enable_updates = maybe')), 'not a boolean: default on');
	ok(!A.local_only(base + '[socket]\nlisten_address[0] = 0.0.0.0\n'), 'tcp');
	ok(!A.local_only(base + '[plugin_services]\nfoo = /usr/lib/libfoo.so\n'), 'plugin');
	ok(A.local_only(base + '; enable_sink = yes\n# [plugin_tasks]\n'), 'comments');
	ok(A.local_only(replace(base, 'enable_updates = no', 'enable_updates = off ; inline')), 'inline comment');
});

test('app ids and names', () => {
	eq(map(['netify.youtube', 'Unknown', '', null, 'NETIFY.Netflix', 'bad id!', 'netify.some-new_app'], A.app_id),
		['netify.youtube', 'unknown', 'unknown', 'unknown', 'netify.netflix', 'unknown', 'netify.some-new_app']);
	eq(map(['netify.youtube', 'netify.icloud', 'netify.whatsapp', 'netify.tiktok', 'netify.some-new_app', 'unknown', 'netify'],
		A.app_name), ['YouTube', 'iCloud', 'WhatsApp', 'TikTok', 'Some New App', 'Unknown', 'Netify']);
	eq([A.app_category('netify.zoom'), A.app_category('netify.other-thing')], ['calls', null]);
});

const flow = (app, mac, local, other, extra) => ({
	detected_application_name: app, local_mac: mac, local_bytes: local, other_bytes: other,
	other_type: 'remote', ip_nat: false, ...(extra ?? {}),
});

test('export: per-flow bytes, internet traffic only', () => {
	const doc = { flows: {
		'br-lan': [
			flow('netify.youtube', '8c:79:f5:1a:22:41', 1000, 50000),
			flow('Unknown', 'f0:18:98:4c:9e:10', 10, 20),
			flow('netify.nas', '00:11:32:8e:4f:02', 5000, 5000, { other_type: 'local' }),
			flow('netify.youtube', '8c:79:f5:1a:22:41', 0, 0),
			flow('netify.zoom', '00:00:00:00:00:00', 7, 8),
			flow('netify.zoom', 'f0:18:98:4c:9e:10', 1, 2, { ip_nat: true }),
			'junk',
		],
		'eth1': 'junk',
	}, version: 1.9 };

	eq(A.parse_export(sprintf('%J', doc)), [
		{ app: 'netify.youtube', mac: '8C:79:F5:1A:22:41', rx: 50000, tx: 1000 },
		{ app: 'unknown', mac: 'F0:18:98:4C:9E:10', rx: 20, tx: 10 },
		{ app: 'netify.zoom', mac: null, rx: 8, tx: 7 },
	]);
	eq(A.parse_export('{"type":"agent_status"}'), [], 'no flows');
	eq(A.parse_export('not json'), null);
	eq(A.parse_export(null), null);
});

const lt = (t) => {
	// A fixed zone (UTC+1) so the test does not depend on the host's.
	const g = gmtime(t + 3600);

	return g;
};
const tl = (x) => timegm(x) - 3600;

test('day keys and midnight', () => {
	eq(A.day_key(T0, lt), '2026-11-22');
	eq(A.midnight(T0, lt, tl) % 86400, 86400 - 3600);
	ok(A.midnight(T0, lt, tl) <= T0 && T0 - A.midnight(T0, lt, tl) < 86400);
});

test('ingest adds up per app and per device; rollover keeps 7 days of app totals', () => {
	let s = A.check_state(null, T0, '2026-11-22');

	eq([s.since, s.day, s.today, s.days], [T0, '2026-11-22', {}, []]);

	A.ingest(s, [
		{ app: 'netify.youtube', mac: 'AA:00:00:00:00:01', rx: 100, tx: 10 },
		{ app: 'netify.youtube', mac: 'AA:00:00:00:00:02', rx: 50, tx: 5 },
		{ app: 'netify.zoom', mac: null, rx: 7, tx: 3 },
	], T0 - 5, T0);
	A.ingest(s, [{ app: 'netify.youtube', mac: 'AA:00:00:00:00:01', rx: 1, tx: 1 }], T0 + 55, T0 + 60);

	eq(s.today, {
		'netify.youtube': { rx: 151, tx: 16, devices: { 'AA:00:00:00:00:01': [101, 11], 'AA:00:00:00:00:02': [50, 5] } },
		'netify.zoom': { rx: 7, tx: 3, devices: {} },
	});
	eq([s.mtime, s.updated], [T0 + 55, T0 + 60]);

	let v = A.view(s);

	eq(v.apps[0], { id: 'netify.youtube', name: 'YouTube', rx: 151, tx: 16, category: 'video',
		devices: [{ mac: 'AA:00:00:00:00:01', rx: 101, tx: 11 }, { mac: 'AA:00:00:00:00:02', rx: 50, tx: 5 }] });
	eq(v.days, [{ day: '2026-11-22', apps: [{ id: 'netify.youtube', name: 'YouTube', rx: 151, tx: 16 }, { id: 'netify.zoom', name: 'Zoom', rx: 7, tx: 3 }] }]);
	eq([v.since, v.updated], [T0, T0 + 60]);

	// Next day: today moves to the history, devices are dropped, since is midnight.
	A.rollover(s, '2026-11-23', T0 + 40000);
	eq([s.day, s.today, s.since], ['2026-11-23', {}, T0 + 40000]);
	eq(s.days, [{ day: '2026-11-22', apps: { 'netify.youtube': [151, 16], 'netify.zoom': [7, 3] } }]);
	eq(A.rollover(s, '2026-11-23', 0).since, T0 + 40000, 'same day: unchanged');

	// Ten more days, one app each: 6 older days are kept, plus today.
	for (let d = 24; d <= 33; d++) {
		A.ingest(s, [{ app: 'netify.steam', mac: null, rx: d, tx: 0 }], d, d);
		A.rollover(s, sprintf('2026-11-%02d', d), 0);
	}

	eq(length(s.days), 6);
	eq(s.days[0].day, '2026-11-27');
	v = A.view(s);
	eq(length(v.days), 7);
	eq(v.days[6], { day: '2026-11-33', apps: [] });

	// A day without traffic adds nothing to the history; a clock going back drops later days.
	A.rollover(s, '2026-11-28', 0);
	eq(map(s.days, (d) => d.day), ['2026-11-27']);
});

test('caps: apps go to "other", devices beyond the cap are not detailed', () => {
	const s = A.fresh(T0, '2026-11-22');
	const flows = [];

	for (let i = 0; i < A.KEEP_APPS + 5; i++)
		push(flows, { app: `netify.app${i}`, mac: null, rx: 1000 + i, tx: 0 });

	for (let i = 0; i < A.KEEP_DEVICES + 3; i++)
		push(flows, { app: 'netify.app0', mac: sprintf('AA:00:00:00:00:%02X', i), rx: 1, tx: 1 });

	A.ingest(s, flows, 1, 1);
	eq(length(keys(s.today)), A.KEEP_APPS + 1);
	eq(s.today.other.rx, 1100 + 1101 + 1102 + 1103 + 1104);
	eq(length(keys(s.today['netify.app0'].devices)), A.KEEP_DEVICES);
	eq(s.today['netify.app0'].rx, 1000 + A.KEEP_DEVICES + 3, 'app total still counts every device');

	const v = A.view(s);

	eq(length(v.apps), A.VIEW_APPS);
	eq(v.apps[0].id, 'other');
	eq(v.apps[0].name, 'Other');
	eq(length(filter(v.apps, (a) => a.id == 'netify.app0')[0]?.devices ?? []), A.VIEW_DEVICES, 'devices in a reply');
	eq(length(v.days[0].apps), A.VIEW_APPS);
});

test('a bad state starts fresh', () => {
	eq(A.check_state({ v: 2 }, T0, 'd').since, T0);
	eq(A.check_state('x', T0, 'd').day, 'd');
});

test('service: UCI enabled and a boot link', () => {
	eq(A.uci_section([{ '.type': 'other', '.name': 'a' }, { '.type': 'netifyd', '.name': 'cfg01' }]), 'cfg01');
	eq(A.uci_section(null), null);
	ok(A.service_enabled('1', ['S50dropbear', 'S50netifyd']));
	ok(!A.service_enabled('1', ['S50dropbear']), 'installed with --no-scripts: not enabled yet');
	ok(!A.service_enabled('0', ['S50netifyd']));
	ok(!A.service_enabled(null, null));
});

done();
