// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Public address (#426): the checks on the service's answers and the rules of the automatic mode
// ('orbo.pubip'), then the plugin and the runner against a fake network, DNS and service.

'use strict';

import { test, eq, ok, done } from 't';
import * as P from 'orbo.pubip';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const T0 = 1795350000;
const DIR = '/tmp/orbo/pubip';

/* ── pure logic ──────────────────────────────────────────────────────── */

test('settings: off by default, https only', () => {
	eq(P.settings(null), { auto: false, url: 'https://stat.ripe.net/data', service: 'stat.ripe.net' });
	eq(P.settings({ auto: '1', url: 'https://ip.example.org:8443/data/' }),
		{ auto: true, url: 'https://ip.example.org:8443/data', service: 'ip.example.org' });

	for (let bad in ['http://stat.ripe.net/data', 'https://a b', "https://a/'; reboot '", 'https://-x', 'https://', ['x']])
		eq(P.settings({ url: bad }).url, 'https://stat.ripe.net/data', sprintf('%J', bad));
});

test('addresses', () => {
	for (let ip in ['203.0.113.7', '100.63.255.255', '100.128.0.1', '172.32.0.1', '2001:db8::1'])
		ok(P.is_public(ip), ip);

	for (let ip in ['10.1.2.3', '100.64.0.1', '100.127.255.255', '172.16.0.1', '192.168.1.1', '192.0.0.2', '169.254.1.1', '127.0.0.1',
		'0.0.0.0', '224.0.0.1', '255.255.255.255', 'fe80::1', 'fd00::1', '::1', '::', '1.2.3', 'x', '', null, 5])
		ok(!P.is_public(ip), `${ip}`);

	ok(P.within('203.0.113.7', '203.0.112.0', 20));
	ok(!P.within('203.0.113.7', '203.0.112.0', 24));
	ok(P.within('203.0.113.7', '0.0.0.0', 0));
	ok(P.within('2001:db8:12:ff::1', '2001:db8:12:80::', 57));
	ok(!P.within('2001:db8:12:7f::1', '2001:db8:12:80::', 57));
	ok(!P.within('203.0.113.7', '2001:db8::', 0));
	ok(!P.within('203.0.113.7', '203.0.113.7', 33));

	eq(map(['wan', 'wan6', 'wan_6', 'wan_4', 'wan2', 'wan26', 'wan2_6', 'wwan', 'lan', 'wan7', null], P.uplink_of),
		['wan', 'wan', 'wan', 'wan', 'wan2', 'wan2', 'wan2', 'wwan', null, null, null]);
});

const V4 = (nexthop) => ({ target: '0.0.0.0', mask: 0, nexthop });
const V6 = (nexthop) => ({ target: '::', mask: 0, nexthop, source: '2001:db8:1::/48' });

function network() {
	return { interface: [
		{ interface: 'lan', up: true, l3_device: 'br-lan', 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], route: [] },
		{ interface: 'wan', up: true, l3_device: 'eth1', 'ipv4-address': [{ address: '203.0.113.7', mask: 24 }], route: [V4('203.0.113.1')] },
		{ interface: 'wan6', up: true, l3_device: 'eth1', 'ipv6-address': [{ address: '2001:db8:9::1b4', mask: 128 }],
			'ipv6-prefix': [{ address: '2001:db8:1::', mask: 48 }], route: [V6('fe80::1')] },
		{ interface: 'wan2', up: true, l3_device: 'pppoe-wan2', 'ipv4-address': [{ address: '100.64.3.4', mask: 32 }], route: [V4('0.0.0.0')] },
		{ interface: 'wwan', up: false, route: [] },
	] };
}

test('the way out of a line', () => {
	eq(P.line_of(network(), 'wan'), {
		ipv4: { device: 'eth1', gateway: '203.0.113.1', address: '203.0.113.7' },
		ipv6: { device: 'eth1', nets: [['2001:db8:1::', 48], ['2001:db8:9::', 64]], gateway: 'fe80::1' },
		own: '203.0.113.7 2001:db8:1::/48 2001:db8:9::/64',
	});
	eq(P.line_of(network(), 'wan2'), { ipv4: { device: 'pppoe-wan2', address: '100.64.3.4' }, own: '100.64.3.4' });
	eq(P.line_of(network(), 'wwan'), null);
	eq(P.line_of(null, 'wan'), null);

	// DS-Lite: IPv4 on netifd's own child interface. A device name that is not one is refused.
	eq(P.line_of({ interface: [
		{ interface: 'wan', up: true, l3_device: 'eth1', route: [] },
		{ interface: 'wan_4', up: true, l3_device: 'ds-wan_4', 'ipv4-address': [{ address: '192.0.0.2' }], route: [V4()] },
	] }, 'wan').ipv4, { device: 'ds-wan_4', address: '192.0.0.2' });
	eq(P.line_of({ interface: [{ interface: 'wan', up: true, l3_device: 'a;reboot', route: [V4()] }] }, 'wan'), null);
});

test("another line's address is recognised", () => {
	const wan = P.line_of(network(), 'wan'), wan2 = P.line_of(network(), 'wan2');

	ok(!P.is_elsewhere(wan, 'ipv4', '203.0.113.7'));
	ok(P.is_elsewhere(wan, 'ipv4', '198.51.100.9'));
	ok(!P.is_elsewhere(wan, 'ipv6', '2001:db8:1:5::1'), 'delegated prefix');
	ok(!P.is_elsewhere(wan, 'ipv6', '2001:db8:9::77'), 'temporary address');
	ok(P.is_elsewhere(wan, 'ipv6', '2001:db8:ffff::1'));
	ok(!P.is_elsewhere(wan2, 'ipv4', '198.51.100.9'), 'CGNAT: always another address');
});

test('commands', () => {
	const wan = P.line_of(network(), 'wan'), wan2 = P.line_of(network(), 'wan2');

	eq(P.route_cmd('ip', 'ipv4', wan.ipv4, ['198.51.100.10', '198.51.100.11']),
		'ip -4 route add default via 203.0.113.1 dev eth1 onlink table 795 && ip -4 rule add to 198.51.100.10 iif lo lookup 795 priority 795 && ' +
		'ip -4 rule add to 198.51.100.11 iif lo lookup 795 priority 795 2>/dev/null');
	eq(P.route_cmd('ip', 'ipv6', wan.ipv6, ['2001:db8:5::1']),
		'ip -6 route add default via fe80::1 dev eth1 table 795 && ip -6 rule add to 2001:db8:5::1 iif lo lookup 795 priority 795 2>/dev/null');
	ok(index(P.route_cmd('ip', 'ipv4', wan2.ipv4, []), 'default dev pppoe-wan2 table') > 0);
	eq(P.route_dev('198.51.100.10 via 203.0.113.1 dev eth1 table 795 src 203.0.113.7 uid 0 \n    cache'), 'eth1');
	eq(P.route_dev(''), null);
	ok(index(P.fetch_cmd('https://x/', 'ipv6'), '--no-check-certificate') < 0);
	ok(index(P.fetch_cmd('https://x/', 'ipv6'), "uclient-fetch -6 -q -T 8 -O - 'https://x/'") > 0);
});

const body = (data) => sprintf('%J', { status: 'ok', data });

test('answers: exit status, size, JSON', () => {
	eq(P.answer(body({ ip: '203.0.113.7' }) + '\nrc=0\n'), { data: { ip: '203.0.113.7' } });
	eq(P.answer('\nrc=5\n'), { error: 'certificate' });
	eq(P.answer('\nrc=8\n'), { error: 'refused' });
	eq(P.answer('\nrc=4\n'), { error: 'unreachable' });
	eq(P.answer('\nrc=143\n'), { error: 'unreachable' }, 'killed by the time limit');

	for (let bad in [null, '', body({}), '<html>\nrc=0\n', '[1]\nrc=0\n', '{"status":"ok","data":[1]}\nrc=0\n', '{"status":"error","data":{}}\nrc=0\n'])
		eq(P.answer(bad), { error: 'bad-answer' }, bad);
});

test('text: UTF-8 without control or direction characters, cut between characters', () => {
	eq(P.text('EXAMPLE - Télécom ✓ 𝄞', 120), 'EXAMPLE - Télécom ✓ 𝄞');
	eq(P.text('aé', 2), 'a');
	eq(P.text('<b>x</b>', 80), '<b>x</b>', 'the UI escapes');

	for (let bad in [null, 5, {}, '', '  ', 'a\nb', 'a\x00b', 'a\x7f', '\xff', '\xc3', '\xc0\xaf', '\xe2\x80\xae' + 'abc', '\xe2\x80\x8b', '\xc2\x85', '\xef\xbb\xbfx'])
		eq(P.text(bad, 80), null, sprintf('%J', bad));
});

test('fields: anything odd is left out', () => {
	eq(P.parse_ip({ ip: '203.0.113.7' }, 'ipv4'), '203.0.113.7');
	eq(P.parse_ip({ ip: '2001:DB8:0::1' }, 'ipv6'), '2001:db8::1');

	for (let bad in [null, {}, { ip: 5 }, { ip: ['203.0.113.7'] }, { ip: '2001:db8::1' }, { ip: '10.0.0.1' }, { ip: "203.0.113.7'; reboot" }])
		eq(P.parse_ip(bad, 'ipv4'), null, sprintf('%J', bad));

	const ip = '203.0.113.7';

	eq(P.parse_network({ resource: '203.0.113.0/24', asns: [{ asn: 64500, holder: 'EXAMPLE - Example Telecom' }] }, ip),
		{ prefix: '203.0.113.0/24', asn: 64500, holder: 'EXAMPLE - Example Telecom' });
	eq(P.parse_network({ resource: '203.0.113.0/24', asns: [] }, ip), { prefix: '203.0.113.0/24' });
	eq(P.parse_network({ resource: '198.51.100.0/24', asns: [{ asn: 4294967296, holder: 'x' }] }, ip), {}, 'not its block, not an AS');
	eq(P.parse_network({ resource: '203.0.113.0/2x', asns: { asn: 1 } }, ip), {});
	eq(P.parse_network({ resource: '203.0.113.0/24', asns: [{ asn: 64500, holder: 'a\nb' }] }, ip), { prefix: '203.0.113.0/24', asn: 64500 });
	eq(P.parse_network(null, ip), {});

	eq(P.parse_name({ result: ['host-7.example.net.'] }), 'host-7.example.net');

	for (let bad in [null, {}, { result: null }, { result: [] }, { result: [5] }, { result: ['a b'] }, { result: ['<img>'] }, { result: [sprintf('%0300d', 0)] }])
		eq(P.parse_name(bad), null, sprintf('%J', bad));

	const geo = (l) => ({ located_resources: [{ locations: [l] }] });

	eq(P.parse_place(geo({ country: 'FR', city: 'Orléans', latitude: 1 })), { country: 'FR', city: 'Orléans' });
	eq(P.parse_place(geo({ country: 'US', city: '' })), { country: 'US' });

	for (let bad in [null, {}, geo(null), geo({ country: '' }), geo({ country: 'fr' }), geo({ country: 'FRA' }), geo({ country: 5 }), { located_resources: 'x' }])
		eq(P.parse_place(bad), null, sprintf('%J', bad));

	eq(P.parse_registry({ located_resources: [{ location: 'NL' }] }), { country: 'NL', registered: true });
	eq(P.parse_registry({ located_resources: [{ location: '?' }] }), null);
});

test('automatic mode: when it looks', () => {
	const on = { auto: true }, wan = P.line_of(network(), 'wan'), nat = P.line_of(network(), 'wan2');
	const rec = (age, more) => ({ tried: T0 - age, own: wan.own, result: {}, ...(more ?? {}) });

	eq(P.due({ auto: false }, null, wan, T0, 'ifup'), false, 'off');
	eq(P.due(on, null, null, T0, 'ifup'), false, 'no line');
	eq(P.due(on, null, wan, T0), true, 'never looked');
	eq(P.due(on, rec(86400), wan, T0, 'ifup'), false, 'same address');
	eq(P.due(on, rec(1799, { own: 'x' }), wan, T0, 'ifup'), false, 'too soon');
	eq(P.due(on, rec(1800, { own: 'x' }), wan, T0), true, 'changed');
	eq(P.due(on, rec(-60), wan, T0), true, 'the clock went back');
	eq(P.due(on, { tried: T0 - 1800, own: nat.own }, nat, T0, 'ifup'), true, 'behind a NAT, a new connection may have a new address');
	eq(P.due(on, { tried: T0 - 1800, own: nat.own }, nat, T0), false);
	eq(P.due(on, { tried: T0 - 299, error: 'dns' }, wan, T0), false);
	eq(P.due(on, { tried: T0 - 300, error: 'dns' }, wan, T0), true);
	eq(P.due(on, { tried: T0 - 5, error: 'certificate' }, wan, T0, 'clock'), true, 'the clock was wrong');
	eq(P.due(on, { tried: T0 - 5, error: 'dns' }, wan, T0, 'clock'), false);
});

/* ── plugin and runner ───────────────────────────────────────────────── */

const SERVICE = { ipv4: '198.51.100.10', ipv6: '2001:db8:5::1' };

/** A router with two lines; the service sees each line's address, by the device its rule leads to. */
function router() {
	const F = {
		wall: T0, dirs: {}, files: { '/lib/libustream-ssl.so': '' }, system: [], asked: [], tables: {}, rules: {},
		uciconf: {
			orbo: { main: { '.type': 'orbo' } },
			network: { wan: { '.type': 'interface' }, wan2: { '.type': 'interface' } },
		},
		dump: network(),
		usual: 'eth1',
		dns: SERVICE,
		seen: { 'eth1 -4': '203.0.113.7', 'eth1 -6': '2001:db8:1::1', 'pppoe-wan2 -4': '192.0.2.99' },
		rc: {},
		rules_work: true,
	};

	F.call = (obj, method) => obj == 'network.interface' && method == 'dump' ? F.dump : null;
	F.popen = (cmd) => {
		if (index(cmd, 'while ') == 0) {
			F.rules = {};
			F.tables = {};

			return { out: '', rc: 0 };
		}

		let m = match(cmd, /^ip (-[46]) route add default .*dev ([^ ]+) .*table 795 &&/);

		if (m) {
			F.tables[m[1]] = m[2];

			for (let r in match(cmd, /rule add to ([^ ]+) iif lo/g))
				if (F.rules_work)
					F.rules[r[1]] = m[2];

			return { out: '', rc: 0 };
		}

		m = match(cmd, /^ip (-[46]) route get ([^ ]+) /);

		if (m)
			return { out: `${m[2]} dev ${F.rules[m[2]] ?? F.usual} src 192.0.2.1\n`, rc: 0 };

		m = match(cmd, /uclient-fetch (-[46]) .* 'https:\/\/stat\.ripe\.net\/data\/([a-z-]+)\/data\.json(\?resource=([^']+))?'/);

		if (!m)
			return null;

		const what = m[2], dev = F.rules[m[1] == '-6' ? SERVICE.ipv6 : SERVICE.ipv4] ?? F.usual;

		push(F.asked, `${dev} ${m[1]} ${what}${m[4] ? ` ${m[4]}` : ''}`);

		if (F.rc[what])
			return { out: `\nrc=${F.rc[what]}\n`, rc: 0 };

		const data = {
			'whats-my-ip': { ip: F.seen[`${dev} ${m[1]}`] },
			'prefix-overview': { resource: m[1] == '-6' ? '2001:db8::/32' : '203.0.113.0/24', asns: [{ asn: 64500, holder: 'EXAMPLE - Example Telecom' }] },
			'reverse-dns-ip': { result: m[1] == '-6' ? null : ['host-7.example.net'] },
			'maxmind-geo-lite': F.geo ?? { located_resources: [{ locations: [{ country: 'FR', city: 'Lyon' }] }] },
			'rir-geo': { located_resources: [{ location: 'NL' }] },
		}[what];

		return { out: `${body(data)}\nrc=0\n`, rc: 0 };
	};

	return F;
}

global.ORBO_PUBIP_TEST = true;
global.time = () => global.FAKE.wall;
global.clock = () => [1000, 0];
global.sleep = (ms) => { global.FAKE.slept = ms; };
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };
global.FAKE = router();

const real_require = require;

global.require = (name) => name == 'socket' ? {
	AF_INET: 2, AF_INET6: 10, SOCK_STREAM: 1,
	addrinfo: (host, port, hints) => {
		const ip = global.FAKE.dns[hints.family == 10 ? 'ipv6' : 'ipv4'];

		return ip ? [{ addr: { address: ip } }] : null;
	},
} : real_require(name);

const here = sourcepath(0, true);
const runner = loadfile(here + '/../../libexec/orbo-pubip')();
const api = loadfile(here + '/../../ucode/orbo-pubip.uc')()['orbo.pubip'];

function call(method, args) {
	let r = null;
	const ret = api[method].call({ args: args ?? {}, reply: (data, code) => { r = { code, data }; } });

	return r ?? { code: 0, data: ret };
}

const line = (id) => filter(call('status').data.lines, (l) => l.interface == id)[0];

test('nothing is asked before the button', () => {
	global.FAKE = router();
	eq(call('status').data, { auto: false, service: 'stat.ripe.net', lines: [
		{ interface: 'wan', running: false, due: false }, { interface: 'wan2', running: false, due: false },
	] });
	runner.main(['event', 'wan', 'ifup']);
	runner.main(['all']);
	eq(global.FAKE.asked, []);
	eq(global.FAKE.system, []);
});

test('lookup: started detached, once', () => {
	eq(call('lookup', { interface: 'lan' }).data.error.fields, { interface: 'bad-value' });
	eq(call('lookup', { interface: 'wwan' }).data.error.kind, 'not-found');
	eq(map(call('lookup', { interface: 'wan' }).data.lines, (l) => l.running), [true, false]);
	call('lookup', { interface: 'wan' });
	eq(global.FAKE.system, ['/usr/libexec/orbo-pubip run wan </dev/null >/dev/null 2>&1 &']);
	eq(global.FAKE.asked, [], 'rpcd itself asks nothing');
	global.FAKE.wall += 200;
	eq(line('wan').running, false, 'a runner that died');
});

test('a whole lookup, IPv4 then IPv6', () => {
	const F = global.FAKE = router();

	runner.main(['run', 'wan']);
	eq(F.asked, [
		'eth1 -4 whats-my-ip', 'eth1 -4 prefix-overview 203.0.113.7', 'eth1 -4 reverse-dns-ip 203.0.113.7', 'eth1 -4 maxmind-geo-lite 203.0.113.7',
		'eth1 -6 whats-my-ip', 'eth1 -6 prefix-overview 2001:db8:1::1', 'eth1 -6 reverse-dns-ip 2001:db8:1::1',
	]);
	eq(line('wan'), { interface: 'wan', running: false, tried: T0, result: {
		at: T0,
		ipv4: { ip: '203.0.113.7', prefix: '203.0.113.0/24', asn: 64500, holder: 'EXAMPLE - Example Telecom', name: 'host-7.example.net' },
		place: { country: 'FR', city: 'Lyon' },
		ipv6: { ip: '2001:db8:1::1', prefix: '2001:db8::/32', asn: 64500, holder: 'EXAMPLE - Example Telecom' },
	}, changed: false, due: false });
	eq([F.rules, F.tables], [{}, {}], 'nothing left behind');
	eq([F.dirs[`${DIR}/lock`], F.files[`${DIR}/wan.run`]], [null, null]);
	eq(F.perms[`${DIR}/wan.json.tmp`], 0600);
	eq(F.system, [], 'no other command');

	F.dump.interface[1]['ipv4-address'][0].address = '203.0.113.8';
	eq(line('wan').changed, true);
});

test('the second line is asked about through itself', () => {
	const F = global.FAKE = router();

	runner.main(['run', 'wan2']);
	eq(uniq(map(F.asked, (a) => split(a, ' ')[0])), ['pppoe-wan2']);

	const r = line('wan2').result;

	eq(r.ipv4.ip, '192.0.2.99');
	eq(r.ipv4.prefix, null, 'a block the address is not in');
	eq(r.via, null, 'the usual way is the other line, not a VPN');
});

test('no rule, no question: never through another line', () => {
	const F = global.FAKE = router();

	F.rules_work = false;
	runner.main(['run', 'wan2']);
	eq(F.asked, []);
	eq(line('wan2').error, 'other-line');
});

test('a VPN: said, and never shown as the line', () => {
	const F = global.FAKE = router();

	F.usual = 'wg0';
	runner.main(['run', 'wan']);
	eq([line('wan').result.via, line('wan').result.ipv4.ip], ['wg0', '203.0.113.7']);

	F.seen['eth1 -4'] = '198.51.100.77';
	F.asked = [];
	runner.main(['run', 'wan']);

	const r = line('wan').result;

	eq([r.elsewhere, r.ipv4, r.ipv6?.ip], [['ipv4'], null, '2001:db8:1::1']);
	ok(index(join(' ', F.asked), '198.51.100.77') < 0, 'nothing more is asked about it');
	ok(index(F.files[`${DIR}/wan.json`], '198.51.100.77') < 0);
});

test('failures and partial answers', () => {
	let F = global.FAKE = router();

	F.dns = {};
	runner.main(['run', 'wan']);
	eq([line('wan').error, F.asked], ['dns', []]);

	F.dns = SERVICE;
	F.rc = { 'whats-my-ip': 5 };
	runner.main(['run', 'wan']);
	eq([line('wan').error, line('wan').result], ['certificate', null]);

	F.rc = { 'prefix-overview': 4, 'reverse-dns-ip': 4, 'maxmind-geo-lite': 8 };
	runner.main(['run', 'wan2']);
	eq(line('wan2').result, { at: T0, ipv4: { ip: '192.0.2.99' }, place: { country: 'NL', registered: true }, partial: true });

	F.rc = {};
	F.dump.interface[1].up = false;
	F.dump.interface[2].up = false;
	runner.main(['run', 'wan']);
	eq(line('wan').error, 'offline');

	delete F.files['/lib/libustream-ssl.so'];
	runner.main(['run', 'wan2']);
	eq(line('wan2').error, 'no-tls');
});

test('automatic mode', () => {
	const F = global.FAKE = router();

	eq(call('configure', {}).data.error.fields, { auto: 'required' });
	eq(call('configure', { auto: true }).data.auto, true);
	eq(F.uciconf.orbo.pubip, { '.type': 'pubip', auto: '1' });
	eq(F.system, ['/usr/libexec/orbo-pubip all </dev/null >/dev/null 2>&1 &']);
	eq(line('wan').due, true);

	runner.main(['all']);
	eq(length(F.asked), 11);
	runner.main(['all']);
	runner.main(['event', 'wan6', 'ifupdate']);
	runner.main(['event', 'lan', 'ifup']);
	eq(length(F.asked), 11, 'once');

	F.dump.interface[1]['ipv4-address'][0].address = F.seen['eth1 -4'] = '203.0.113.8';
	runner.main(['event', 'wan', 'ifup']);
	eq(length(F.asked), 11, 'not twice in 30 minutes');
	F.wall += 1800;
	runner.main(['event', 'wan', 'ifup']);
	eq([length(F.asked), line('wan').result.ipv4.ip, F.slept], [18, '203.0.113.8', 15000]);

	call('configure', { auto: false });
	eq(F.uciconf.orbo.pubip.auto, '0');
	eq(length(F.system), 1);

	F.files['/var/run/orbo/apply.json'] = sprintf('%J', { state: 'confirming', deadline: 1050 });
	eq(call('configure', { auto: true }).data.error.kind, 'conflict');
});

done();
