// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// banIP (#364): the pure logic (router/lib/orbo/banip.uc), then the rpcd plugin and the helper
// (router/libexec/orbo-banip) against fake files, UCI, netifd and init script.

'use strict';

import { test, eq, ok, done } from 't';
import * as B from 'orbo.banip';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const T0 = 1798200000;

test('canonical addresses', () => {
	eq(map(['203.0.113.7', '203.0.113.7/24', '203.0.113.7/32', '10.1.2.3/12', '2001:DB8::1/32', '2001:db8::1', 'x', '1.2.3', '1.2.3.4/33', ''], B.canonical),
		['203.0.113.7', '203.0.113.0/24', '203.0.113.7', '10.0.0.0/12', '2001:db8::/32', '2001:db8::1', null, null, null, null]);
});

test('address_issue', () => {
	eq(map(['203.0.113.0/24', '2001:db8::/32', '', null, 'example.com', '0.0.0.0/0', '127.0.0.1', '::1', '::/0', '8.0.0.0/7', '2000::/3', "1.2.3.4; reboot"], B.address_issue),
		[null, null, 'required', 'required', 'bad-address', 'bad-address', 'bad-address', 'bad-address', 'bad-address', 'too-wide', 'too-wide', 'bad-address']);
	eq(B.clean_name("Office #2\n10.0.0.0/8"), 'Office  2 10.0.0.0/8');
});

const FILE = '# my own notes\n198.51.100.7   # Office\n00:11:22:33:44:55\nvpn.example.com\n203.0.113.9   # \'vpn.example.com\' added on 2026-12-25 10:00:00\n192.0.2.10/24                                # uplink added on 2026-12-25 10:00:00\n';

test('the allow list file: the user\'s lines are kept as they are', () => {
	eq(B.parse_allow(FILE), [
		{ address: '198.51.100.7', kind: 'ip', auto: false, name: 'Office' },
		{ address: '00:11:22:33:44:55', kind: 'mac', auto: false },
		{ address: 'vpn.example.com', kind: 'domain', auto: false },
		{ address: '203.0.113.9', kind: 'ip', auto: true },
		{ address: '192.0.2.10/24', kind: 'ip', auto: true },
	]);

	const once = B.with_auto(FILE, ['10.0.0.0/8', 'fc00::/7']);

	eq(index(once, FILE), 0);
	eq(B.with_auto(once, ['10.0.0.0/8', 'fc00::/7']), once, 'same addresses, same file');
	eq(B.with_auto(once, []), FILE);
	eq(B.with_auto(substr(FILE, 0, -1), []), FILE, 'a last line without a newline');
	eq(B.with_auto(null, []), '');

	eq(B.without_entry(FILE, '198.51.100.7'), replace(FILE, '198.51.100.7   # Office\n', ''));
	ok(index(B.without_entry(FILE, 'vpn.example.com'), 'vpn.example.com') < 0, 'with the addresses of the domain');
	eq(B.without_entry(FILE, '192.0.2.10/24'), null, 'not one of the user\'s');
	eq(B.without_entry(once, '10.0.0.0/8'), null);
	eq(B.has_entry(FILE, '198.51.100.7'), true);
	eq(B.has_entry(FILE, '203.0.113.9'), false);
});

const CFG = {
	firewall: {
		lanz: { '.type': 'zone', name: 'lan', network: ['lan'] },
		wanz: { '.type': 'zone', name: 'wan', network: ['wan', 'wan6'] },
		wan2z: { '.type': 'zone', name: 'internet2', network: ['wan2'] },
		vpnz: { '.type': 'zone', name: 'vpnclient', network: ['vpnc'] },
	},
	network: {
		lan: { '.type': 'interface', proto: 'static', device: 'br-lan' },
		wan: { '.type': 'interface', proto: 'dhcp', device: 'eth1', dns: ['9.9.9.9'] },
		wan6: { '.type': 'interface', proto: 'dhcpv6', device: 'eth1' },
		wan2: { '.type': 'interface', proto: 'pppoe', device: 'eth2' },
	},
	dhcp: {
		cfg01: { '.type': 'dnsmasq', server: ['127.0.0.1#5053', '/corp.example/198.51.100.53#5353', '1.1.1.1'] },
		lan: { '.type': 'dhcp', dhcp_option: ['6,8.8.8.8,8.8.4.4', '3,192.168.1.1'] },
	},
};

const dump = () => ({ interface: [
	{ interface: 'loopback', up: true, 'ipv4-address': [{ address: '127.0.0.1', mask: 8 }] },
	{ interface: 'lan', up: true, l3_device: 'br-lan', 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }],
		'ipv6-prefix-assignment': [{ address: '2001:db8:1::', mask: 60 }] },
	{ interface: 'wan', up: true, l3_device: 'eth1', device: 'eth1', 'ipv4-address': [{ address: '203.0.113.20', mask: 22 }],
		route: [{ target: '0.0.0.0', mask: 0, nexthop: '203.0.113.1' }], 'dns-server': ['203.0.113.53', 'fe80::1'] },
	{ interface: 'wan6', up: true, l3_device: 'eth1', 'ipv6-address': [{ address: '2001:db8:ff::2', mask: 64 }], route: [{ target: '::', mask: 0, nexthop: 'fe80::1' }] },
	{ interface: 'wan2', up: false, device: 'eth2' },
] });

test('never blocked: private ranges, own addresses, gateways and DNS servers', () => {
	const p = B.protected_addresses(dump(), CFG);

	eq(slice(p, 0, length(B.PRIVATE)), B.PRIVATE);

	for (let a in ['192.168.1.1', '203.0.113.20', '203.0.113.1', '203.0.113.53', '2001:db8:ff::2', '2001:db8:1::/60', '9.9.9.9', '1.1.1.1', '198.51.100.53', '8.8.8.8', '8.8.4.4'])
		ok(index(p, a) >= 0, a);

	ok(index(p, '203.0.112.0/22') < 0, 'not the provider\'s whole subnet');
	eq(filter(p, (a) => match(a, /^(127\.|fe80|::)/)), []);
});

test('uplinks: all of them, only those netifd knows', () => {
	eq(B.uplink_options(dump(), CFG), { ban_ifv4: ['wan', 'wan2'], ban_ifv6: ['wan6'], ban_dev: ['eth1', 'pppoe-wan2'], ban_protov4: '1', ban_protov6: '1' });

	const d = dump();

	d.interface = filter(d.interface, (i) => i.interface != 'wan2');
	eq(B.uplink_options(d, CFG).ban_ifv4, ['wan']);
	eq(B.uplink_options({ interface: [] }, CFG), null);
	eq(B.uplink_options(dump(), { ...CFG, firewall: {} }), null);

	const o = B.uplink_options(dump(), CFG);

	eq(B.changed({ ban_ifv4: ['wan2', 'wan'], ban_ifv6: 'wan6', ban_dev: ['eth1', 'pppoe-wan2'], ban_protov4: '1', ban_protov6: '0' }, o), { ban_protov6: '1' });
});

const FEEDS = sprintf('%J', {
	spamhaus: { url_4: 'https://s/4', rule: 'feed 1', chain: 'inout', descr: 'Spamhaus DROP' }, dshield: { url_4: 'https://d', rule: 'feed 13' },
	debl: { url_4: 'https://b' }, hagezi: { url_4: 'https://h' }, tor: { url_4: 'https://t', descr: 'tor exit nodes' },
	country: { url_4: 'https://c/{country}' }, threatfox: { url_4: 'https://f/{authkey}/x' },
});

test('feeds and the choice of lists', () => {
	const f = B.parse_feeds('', FEEDS);

	eq([f.spamhaus.special, f.country.special, f.threatfox.special], [false, true, true]);
	eq(keys(B.parse_feeds('{ "mine": { "url_4": "http://x" } }', FEEDS)), ['mine']);
	eq(length(B.parse_feeds('{ broken', FEEDS)), 7);
	eq(B.parse_feeds(null, null), {});

	eq(B.lists_issue(['spamhaus'], f, []), null);
	eq([B.lists_issue([], f, []), B.lists_issue(null, f, []), B.lists_issue(['nope'], f, []), B.lists_issue(['country'], f, []), B.lists_issue(['debl', 'debl'], f, [])],
		['required', 'required', 'not-found', 'not-found', 'bad-list']);
	eq(B.lists_issue(['country'], f, ['country']), null, 'chosen in LuCI: may stay');
	eq(B.merge_lists(['tor', 'debl', 'country'], ['spamhaus', 'country', 'tor']), ['tor', 'country', 'spamhaus']);
});

test('settings nobody chose', () => {
	const stock = { '.type': 'banip', '.name': 'global', ban_enabled: '0', ban_debug: '0', ban_autodetect: '1', ban_logterm: ['Exit before auth from', 'luci: failed login'] };

	eq(B.untouched(stock), true);
	eq(B.untouched({ ...stock, ban_dev: ['eth1'], ban_fetchcmd: 'curl' }), true, 'written by banIP itself');
	eq(B.untouched({ ...stock, ban_feed: ['tor'] }), false);
	eq(B.untouched({ ...stock, ban_enabled: '1' }), false);
	eq(B.untouched({ ...stock, ban_logterm: ['sshd: bad'] }), false);
});

test('memory', () => {
	const mem = B.meminfo('MemTotal:         497000 kB\nMemFree:          100 kB\nMemAvailable:     90000 kB\n');

	eq(mem, { total: 485, available: 87 });
	eq([B.memory(mem, ['spamhaus', 'dshield'], []).needed, B.memory(mem, ['spamhaus', 'dshield'], []).issue], [67, null]);
	eq(B.memory(mem, ['spamhaus', 'debl'], []).issue, 'too-low');
	eq(B.memory(mem, ['spamhaus', 'debl'], ['debl', 'spamhaus']).issue, null, 'already loaded');
	eq(B.memory({ total: 120, available: 100 }, ['dshield'], []).issue, 'unsupported');
	eq(B.memory(B.meminfo(null), ['dshield'], []).issue, 'unsupported');
});

const rule = (chain, set, packets) => ({ rule: { family: 'inet', table: 'banIP', chain, expr: [
	{ match: { op: '==', left: { payload: { protocol: 'ip', field: 'saddr' } }, right: `@${set}` } }, { counter: { packets, bytes: packets * 60 } }, { drop: null } ] } });
const nft = (sets, rules) => sprintf('%J', { nftables: [{ metainfo: {} }, { table: { name: 'banIP' } }, ...map(sets, (name) => ({ set: { family: 'inet', name, table: 'banIP' } })), ...rules] });
const NFT = nft(['allowlist.v4', 'spamhaus.v4', 'spamhaus.v6', 'blocklist.v4'],
	[rule('_inbound', 'allowlist.v4', 1000), rule('_inbound', 'spamhaus.v4', 40), rule('_inbound', 'spamhaus.v6', 2), rule('_outbound', 'spamhaus.v4', 3)]);

test('counters and state', () => {
	const t = B.parse_table(NFT);

	eq(t.lists.spamhaus, { inbound: 42, outbound: 3 });
	eq(B.loaded_lists(t), ['allowlist', 'spamhaus', 'blocklist']);
	eq([B.parse_table(''), B.parse_table('{ }')], [null, null]);
	eq([B.element_count('12 345 (chains: 7, sets: 10, rules: 22)'), B.element_count('0 (chains: 0)'), B.element_count(null)], [12345, 0, null]);

	const f = { enabled: true, busy: false, uptime: 9999, selected: ['spamhaus', 'debl'], runtime: { status: 'active' }, table: t };

	eq(B.state_of(f), { state: 'active' });
	eq(B.state_of({ ...f, enabled: false }), { state: 'off' });
	eq(B.state_of({ ...f, busy: true }), { state: 'loading' });
	eq(B.state_of({ ...f, selected: ['debl'] }), { state: 'error', reason: 'no-list' });
	eq(B.state_of({ ...f, table: null }), { state: 'error', reason: 'stopped' });
	eq(B.state_of({ ...f, runtime: null, uptime: 60 }), { state: 'loading' });
	eq(B.state_of({ ...f, runtime: { status: 'error' }, note: 'no-wan' }), { state: 'error', reason: 'no-wan' });
});

test('when to refresh', () => {
	const at = (h, m) => ({ hour: h, min: m });

	eq([B.refresh_due(T0, at(4, 30), T0 - 21 * 3600, 20), B.refresh_due(T0, at(4, 10), T0 - 21 * 3600, 20), B.refresh_due(T0, at(4, 30), T0 - 3600, 20), B.refresh_due(T0, at(12, 0), T0 - 27 * 3600, 20)],
		[true, false, false, true]);
	eq([B.own_cron('0 3 * * * /etc/init.d/banip reload\n'), B.own_cron('#0 3 * * * /etc/init.d/banip reload\n*/5 * * * * /usr/libexec/orbo-banip tick\n')], [true, false]);
});

/* ── the plugin and the helper ───────────────────────────────────────── */

const ALLOW = '/etc/banip/banip.allowlist', RT = '/var/run/banIP/banIP.runtime.json';

global.FAKE = {
	wall: T0, files: { '/proc/uptime': '5000.0 1.0\n', '/proc/meminfo': 'MemTotal: 497000 kB\nMemAvailable: 300000 kB\n' },
	dirs: {}, listings: { '/etc/rc.d': ['S19firewall'] }, uciconf: { ...CFG }, system: [], loads: ['spamhaus.v4', 'dshield.v4'], addrc: 0,
	popen: (cmd) => {
		const F = global.FAKE;

		if (index(cmd, 'nft -tj') == 0)
			return F.table ? { out: F.table, rc: 0 } : { out: '', rc: 1 };

		if (index(cmd, 'nft add element') == 0)
			return { out: '', rc: F.addrc };
	},
	dump,
	call: (object, method) => object == 'network.interface' && method == 'dump' ? global.FAKE.dump() : null,
};
global.time = () => global.FAKE.wall;
global.sleep = (ms) => true;
global.system = (cmd) => {
	const F = global.FAKE;

	push(F.system, cmd);

	if (match(cmd, /^\/etc\/init.d\/banip (start|reload)/)) {
		F.table = nft(F.loads, []);
		F.files[RT] = '{ "status": "active", "element_count": "1 770 (chains: 7, sets: 2, rules: 9)" }';
		F.files['/var/run/banIP/banIP.pid'] = '321\n';
		F.files['/proc/321'] = '';
	}
	else if (index(cmd, '/etc/init.d/banip stop') == 0) {
		delete F.table;
		F.files[RT] = '{ "status": "stopped" }';
		delete F.files['/proc/321'];
	}
	else if (index(cmd, '/etc/init.d/banip enable') == 0)
		F.listings['/etc/rc.d'] = ['S19firewall', 'S95banip'];
	else if (index(cmd, '/etc/init.d/banip disable') == 0)
		F.listings['/etc/rc.d'] = ['S19firewall'];

	return index(cmd, 'nft add element') == 0 ? F.addrc : 0;
};
global.ORBO_BANIP_TEST = true;

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-banip.uc')()['orbo.banip'];
const helper = loadfile(here + '/../../libexec/orbo-banip')();

function call(method, args) {
	let code = 0, data = null;
	const ret = api[method].call({ args: args ?? {}, reply: (d, c) => { data = d; code = c ?? 0; } });

	return { code, data: ret ?? data };
}

const F = global.FAKE;
const inits = () => map(filter(F.system, (c) => index(c, '/etc/init.d/banip') == 0), (c) => split(c, ' ')[1]);

test('plugin: not installed', () => {
	const s = call('status').data;

	eq([s.installed, s.enabled, s.state, s.lists], [false, false, 'off', []]);

	for (let m, a in { setEnabled: { enabled: true, lists: ['spamhaus'] }, setLists: { lists: ['spamhaus'] }, addAllow: { address: '198.51.100.7' }, removeAllow: { address: 'x' }, update: {} })
		eq(call(m, a).data.error.fields, { package: 'not-found' }, m);

	helper.main('tick');
	eq(F.system, []);
});

const stock = () => ({ '.type': 'banip', ban_enabled: '0', ban_debug: '0', ban_autodetect: '1', ban_logterm: ['Exit before auth from', 'luci: failed login'] });

test('plugin: installed, off; too little memory is refused and changes nothing', () => {
	F.files['/etc/init.d/banip'] = 'x';
	F.files['/etc/banip/banip.feeds'] = FEEDS;
	F.files[ALLOW] = FILE;
	F.uciconf.banip = { global: stock() };

	const s = call('status').data;

	eq([s.installed, s.enabled, s.state, s.custom], [true, false, 'off', false]);
	eq(map(s.lists, (l) => [l.id, l.selected, l.recommended]), [['spamhaus', false, true], ['dshield', false, true], ['debl', false, false], ['hagezi', false, false]]);

	// A settings file kept from before, without the service enabled: still off.
	F.uciconf.banip.global.ban_enabled = '1';
	eq(call('status').data.state, 'off');
	F.uciconf.banip.global.ban_enabled = '0';

	eq(call('setEnabled', { enabled: true }).data.error.fields, { lists: 'required' });
	F.files['/proc/meminfo'] = 'MemTotal: 497000 kB\nMemAvailable: 60000 kB\n';

	const e = call('setEnabled', { enabled: true, lists: ['spamhaus'] }).data.error;

	eq([e.kind, e.fields, e.params], ['invalid', { memory: 'too-low' }, { needed: 66, available: 58, total: 485 }]);
	eq([F.uciconf.banip.global, F.system, F.commits], [stock(), [], null]);
	F.files['/proc/meminfo'] = 'MemTotal: 497000 kB\nMemAvailable: 300000 kB\n';
});

test('on: Orbo\'s settings, every uplink, the protected addresses, then banIP', () => {
	const s = call('setEnabled', { enabled: true, lists: ['spamhaus', 'dshield'] }).data;

	eq([s.enabled, s.state], [true, 'loading']);
	eq(F.system, ['/usr/libexec/orbo-banip apply </dev/null >/dev/null 2>&1 &'], 'nothing of banIP runs inside rpcd');
	F.system = [];
	helper.main('apply');

	const g = F.uciconf.banip.global;

	eq([g.ban_enabled, g.ban_feed, g.ban_synlimit, g.ban_loglimit, g.orbo_managed, g.ban_ifv4, g.ban_dev], ['1', ['spamhaus', 'dshield'], '0', '0', '1', ['wan', 'wan2'], ['eth1', 'pppoe-wan2']]);
	eq(inits(), ['enable', 'stop', 'start']);
	eq(index(F.files[ALLOW], FILE), 0, 'the user\'s allow list first, as it was');
	ok(index(F.files[ALLOW], '203.0.113.1 ') > 0, 'gateway');

	const v = call('status').data;

	eq([v.enabled, v.state, v.custom, v.entries], [true, 'active', false, 1770]);
	ok(index(v.automatic, '192.168.0.0/16') >= 0);
	eq(v.allow[0], { address: '198.51.100.7', kind: 'ip', name: 'Office' });
});

test('allow list: in force at once, or through a new start', () => {
	F.system = [];
	eq(call('addAllow', { address: '198.51.100.99/24', name: 'Work\n#x' }).data.allow[-1], { address: '198.51.100.0/24', kind: 'ip', name: 'Work x' });
	eq(F.cmds[-2], "nft add element inet banIP allowlist.v4 '{ 198.51.100.0/24 }' 2>&1");
	eq(F.system, []);
	eq(call('addAllow', { address: '198.51.100.0/24' }).data.error.fields, { address: 'exists' });
	eq(call('addAllow', { address: 'nope' }).data.error.fields, { address: 'bad-address' });
	eq(call('removeAllow', { address: '10.0.0.0/8' }).data.error.kind, 'not-found', 'not Orbo\'s own');
	eq(length(filter(call('removeAllow', { address: '198.51.100.0/24' }).data.allow, (a) => a.address == '198.51.100.0/24')), 0);
	eq(F.system, ['/usr/libexec/orbo-banip apply </dev/null >/dev/null 2>&1 &']);
	helper.main('apply');
});

test('event: a new gateway goes into the running allow list, a new uplink device restarts', () => {
	F.system = [];
	helper.main('event');
	eq(F.system, [], 'nothing new');

	F.dump = () => {
		const d = dump();

		d.interface[2].route[0].nexthop = '203.0.113.2';
		return d;
	};
	helper.main('event');
	eq(F.system, ["nft add element inet banIP allowlist.v4 '{ 203.0.113.2 }' >/dev/null 2>&1"]);
	ok(index(F.files[ALLOW], '203.0.113.1 ') < 0, 'the old one leaves the file');

	F.system = [];
	F.dump = () => {
		const d = dump();

		d.interface[2].l3_device = 'eth7';
		return d;
	};
	helper.main('event');
	eq(inits(), ['enable', 'stop', 'start']);
	F.dump = dump;
	helper.main('event');
});

test('tick: another try at a missing list, later and later; the daily refresh', () => {
	F.loads = ['spamhaus.v4'];
	F.table = nft(F.loads, []);
	F.system = [];
	helper.main('tick');
	eq(inits(), [], 'too soon');
	F.wall += 601;
	helper.main('tick');
	eq(inits(), ['enable', 'stop', 'start']);
	eq([call('status').data.state, filter(call('status').data.lists, (l) => l.selected && !l.loaded)[0].id], ['active', 'dshield']);
	F.wall += 601;
	F.system = [];
	helper.main('tick');
	eq(inits(), []);
	F.wall += 27 * 3600;
	helper.main('tick');
	eq(inits(), ['enable', 'reload'], 'refresh keeps the lists in force');
});

test('lists, update, off', () => {
	F.system = [];
	eq(call('setLists', { lists: [] }).data.error.fields, { lists: 'required' });
	call('setLists', { lists: ['dshield', 'debl'] });
	eq(F.uciconf.banip.global.ban_feed, ['dshield', 'debl']);
	helper.main('apply');
	eq(call('status').data.state, 'error');
	call('update');
	eq(F.system[-1], '/usr/libexec/orbo-banip refresh </dev/null >/dev/null 2>&1 &');
	helper.main('refresh');

	F.system = [];
	eq(call('setEnabled', { enabled: false }).data.state, 'off');
	helper.main('apply');
	eq(inits(), ['stop', 'disable']);
	eq([F.uciconf.banip.global.ban_feed, F.table], [['dshield', 'debl'], null], 'the choice is kept');
	eq(call('update').data.error.kind, 'conflict');
});

test('settings made in LuCI are kept', () => {
	const mine = { ...stock(), ban_feed: ['tor', 'country'], ban_country: ['xx'], ban_synlimit: '10', ban_dev: ['eth1'] };

	F.uciconf.banip.global = { ...mine };
	F.system = [];

	const s = call('status').data;

	eq([s.custom, map(filter(s.lists, (l) => l.selected), (l) => [l.id, l.known, l.description])], [true, [['tor', false, 'tor exit nodes'], ['country', false, null]]]);
	call('setEnabled', { enabled: true, lists: ['tor', 'country', 'spamhaus'] });
	helper.main('apply');
	eq(F.uciconf.banip.global, { ...mine, ban_enabled: '1', ban_feed: ['tor', 'country', 'spamhaus'] });
	ok(index(F.files[ALLOW], '10.0.0.0/8 ') > 0, 'private addresses are protected there too');
});

test('no Internet interface: not started, and said so', () => {
	F.uciconf.banip.global = { ...stock(), ...B.DEFAULTS, orbo_managed: '1', ban_enabled: '1', ban_feed: ['spamhaus'] };
	F.uciconf.firewall = {};
	F.system = [];
	helper.main('apply');
	eq(inits(), ['stop']);
	eq(call('status').data.reason ?? call('status').data.state, 'no-wan');
});

done();
