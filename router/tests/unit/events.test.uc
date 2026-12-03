// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of the event recorder (#63): the pure logic (router/lib/orbo/events.uc) and the RAM
// ring buffer (router/lib/orbo/eventlog.uc) on an in-memory file system with flock bookkeeping.

'use strict';

import { test, eq, ok, done } from 't';
import * as E from 'orbo.events';
import * as EL from 'orbo.eventlog';

const NOW = 1795350000;

/* ── an in-memory fs with append, stat and lock ──────────────────────── */

function memfs() {
	const F = { files: {}, dirs: {}, perms: {}, locks: [], held: 0, fail_open: {} };

	F.readfile = (p) => F.files[p];
	F.stat = (p) => F.dirs[p] ? { type: 'directory' } : (F.files[p] != null ? { type: 'file', size: length(F.files[p]) } : null);
	F.mkdir = (p, mode) => { F.dirs[p] = mode; return true; };
	F.rename = (a, b) => {
		if (F.files[a] == null)
			return false;

		F.files[b] = F.files[a];
		delete F.files[a];
		return true;
	};
	F.open = (p, mode, perm) => {
		if (F.fail_open?.[p])
			return null;

		if (substr(mode, 0, 1) == 'w')
			F.files[p] = '';
		else
			F.files[p] ??= '';

		F.perms[p] ??= perm;

		return {
			write: (s) => { F.files[p] += s; return length(s); },
			lock: (op) => {
				push(F.locks, op);

				if (op == 'u')
					F.held--;
				else
					F.held++;

				return true;
			},
			close: () => true,
		};
	};

	return F;
}

/* ── normalize, encode, decode ───────────────────────────────────────── */

test('normalize keeps valid fields and drops the rest', () => {
	eq(E.normalize({
		ts: NOW, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease',
		params: { ip: '192.168.1.61', name: 'Pixel-8', bad_obj: { a: 1 }, 'Bad-Name': 'x', n: 3, b: true },
		mac: 'D4:3A:2C:6E:55:18', iface: 'lan', extra: 'nope',
	}), {
		ts: NOW, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease',
		params: { ip: '192.168.1.61', name: 'Pixel-8', n: 3, b: 1 },
		mac: 'd4:3a:2c:6e:55:18', iface: 'lan',
	});
});

test('normalize refuses what the UI could not render', () => {
	const base = { ts: NOW, type: 'dhcp', key: 'events.dhcp.lease', params: {} };

	eq(E.normalize({ ...base, type: 'nope' }), null, 'unknown type');
	eq(E.normalize({ ...base, key: 'dhcp.lease' }), null, 'key outside events.*');
	eq(E.normalize({ ...base, key: 'events.<script>' }), null, 'key characters');
	eq(E.normalize({ ...base, ts: 0 }), null, 'no time');
	eq(E.normalize({ ...base, ts: '1795350000' }), null, 'time as string');
	eq(E.normalize('x'), null, 'not an object');
	eq(E.normalize({ ...base, severity: 'loud' }).severity, 'info', 'unknown severity → info');
	eq(E.normalize({ ...base, mac: 'not-a-mac' }).mac, null, 'bad MAC dropped');
	eq(E.normalize({ ...base, iface: 'a b' }).iface, null, 'bad iface dropped');
});

test('long params are cut and the line stays under MAX_LINE', () => {
	let long = '';

	for (let i = 0; i < 300; i++)
		long += 'x';

	const n = E.normalize({ ts: NOW, type: 'system', key: 'events.system.note', params: { a: long } });

	eq(length(n.params.a), 120);

	const params = {};

	for (let i = 0; i < 20; i++)
		params[`p${i}`] = long;

	const line = E.encode({ ts: NOW, type: 'system', key: 'events.system.note', params });

	ok(length(line) <= E.MAX_LINE, 'bounded line');
	ok(index(line, '\n') < 0, 'one line');
	ok(length(json(line).params) <= 8, 'at most 8 params');
});

test('decode skips torn and foreign lines', () => {
	const a = E.encode({ id: 'r00000001', ts: NOW, type: 'apply', key: 'events.apply.kept', params: { changes: 1 } });
	const b = E.encode({ id: 'r00000002', ts: NOW + 1, type: 'apply', key: 'events.apply.started', params: {} });
	const noid = E.encode({ ts: NOW, type: 'apply', key: 'events.apply.kept', params: {} });

	eq(map(E.decode(`\n${a}\n{"id":"r3","ts":\ngarbage\n${noid}\n${b}\n{"id":"r00000004","ts":17`), (e) => e.id),
		['r00000001', 'r00000002']);
	eq(E.decode(null), []);
	eq(E.decode(''), []);
});

/* ── hotplug ─────────────────────────────────────────────────────────── */

test('iface hotplug', () => {
	eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wan', DEVICE: 'eth1' }, NOW), {
		ts: NOW, type: 'interface', severity: 'warning', key: 'events.iface.down',
		params: { iface: 'wan', device: 'eth1' }, iface: 'wan',
	});
	eq(E.hotplug_event('iface', { ACTION: 'ifup', INTERFACE: 'wan2' }, NOW).severity, 'success', 'a WAN coming up');
	eq(E.hotplug_event('iface', { ACTION: 'ifup', INTERFACE: 'guest' }, NOW).severity, 'info', 'a LAN coming up');
	eq(E.hotplug_event('iface', { ACTION: 'ifup-failed', INTERFACE: 'wan' }, NOW).key, 'events.iface.failed');
	eq(E.hotplug_event('iface', { ACTION: 'ifupdate', INTERFACE: 'wan' }, NOW), null, 'renewals are noise');
	eq(E.hotplug_event('iface', { ACTION: 'disconnected', INTERFACE: 'wan' }, NOW), null, 'mwan3 comes from logd');
	eq(E.hotplug_event('iface', { ACTION: 'ifup', INTERFACE: 'loopback' }, NOW), null);
	eq(E.hotplug_event('iface', { ACTION: 'ifup' }, NOW), null);
	eq(E.hotplug_event('iface', { ACTION: 'ifup', INTERFACE: '$(reboot)' }, NOW), null);
});

/* ── one Internet unless dual WAN (#217) ─────────────────────────────── */

const up = (id, mwan3) => ({ interface: id, proto: 'dhcp', up: true, dns: [], mwan3 });
const down = (id, mwan3) => ({ interface: id, proto: 'dhcp', up: false, dns: [], mwan3 });

// The Wi-Fi uplink is the Internet; the wired WAN is unplugged and left out of mwan3.
const WIFI = { uplinks: [down('wan', 'disabled'), up('wwan', 'online')], modems: [], policy: 'balance' };
// Same, the wired WAN still tracked (a stock mwan3 config), no policy of Orbo's.
const WIFI_TRACKED = { uplinks: [down('wan', 'offline'), up('wwan', 'online')], modems: [] };
// Dual WAN failover: Fiber down, Cable carries the traffic.
const DUAL = { uplinks: [down('wan', 'offline'), up('wan2', 'online')], modems: [], policy: 'failover' };

test('uplink of an interface', () => {
	eq(map(['wan', 'wan6', 'wan_6', 'wan2', 'wwan', 'wwan6', 'lan', 'guest', null], E.uplink_of),
		['wan', 'wan', 'wan', 'wan2', 'wwan', 'wwan', null, null, null]);
	eq(E.is_dual(WIFI), false, 'one tracked uplink is not dual WAN');
	eq(E.is_dual(WIFI_TRACKED), false, 'no policy');
	eq(E.is_dual(DUAL), true);
	eq(map(E.shown_uplinks(WIFI_TRACKED), (u) => u.interface), ['wwan']);
	eq(map(E.shown_uplinks(DUAL), (u) => u.interface), ['wan', 'wan2']);
});

test('an uplink not in use going down is not recorded (#217)', () => {
	for (let ov in [WIFI, WIFI_TRACKED]) {
		eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wan' }, NOW, ov), null, 'wan');
		eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wan6' }, NOW, ov), null, 'wan6');
		eq(E.hotplug_event('iface', { ACTION: 'ifup-failed', INTERFACE: 'wan' }, NOW, ov), null, 'failed');
	}

	// The uplink in use, Wi-Fi included, is an outage: a warning.
	const lost = { uplinks: [down('wan', 'disabled'), down('wwan', 'offline')], modems: [] };
	eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wwan' }, NOW, lost)?.severity, 'warning', 'wwan');
	eq(E.hotplug_event('iface', { ACTION: 'ifup', INTERFACE: 'wwan' }, NOW, WIFI)?.severity, 'success', 'wwan up');
	eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wan' }, NOW, lost)?.key, 'events.iface.down',
		'nothing else carries the traffic');

	// Dual WAN: a member that drops is a real problem.
	eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wan' }, NOW, DUAL)?.key, 'events.iface.down', 'dual');

	// One uplink, or no overview: recorded as before.
	eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wan' }, NOW,
		{ uplinks: [down('wan', 'offline')], modems: [] })?.key, 'events.iface.down', 'single');
	eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'wan' }, NOW, null)?.key, 'events.iface.down', 'null');
	eq(E.hotplug_event('iface', { ACTION: 'ifdown', INTERFACE: 'lan' }, NOW, WIFI)?.key, 'events.iface.down', 'lan');
});

test('mwan3 offline lines under the single-Internet rule (#217)', () => {
	const lines = () => [
		E.parse_line('mwan3track[1]: Interface wan (eth1) is offline', NOW),
		E.parse_line('mwan3track[1]: Interface wwan (phy0-sta0) is offline', NOW),
		E.parse_line('mwan3track[1]: Interface wwan (phy0-sta0) is online', NOW),
	];

	eq(map(E.for_uplinks(lines(), WIFI_TRACKED), (e) => [e.iface, e.key]),
		[['wwan', 'events.wan.lost'], ['wwan', 'events.wan.online']], 'unused wan dropped, no backup to switch to');
	eq(map(E.for_uplinks(lines(), DUAL), (e) => e.key),
		['events.wan.offline', 'events.wan.offline', 'events.wan.online'], 'dual WAN unchanged');
	eq(length(E.for_uplinks(lines(), null)), 3, 'no overview');
});

test('dhcp hotplug (dnsmasq dhcp-script)', () => {
	eq(E.hotplug_event('dhcp', {
		ACTION: 'add', MACADDR: 'D4:3A:2C:6E:55:18', IPADDR: '192.168.1.61', HOSTNAME: 'Pixel-8', DNSMASQ_INTERFACE: 'br-lan',
	}, NOW), {
		ts: NOW, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease',
		params: { mac: 'd4:3a:2c:6e:55:18', ip: '192.168.1.61', name: 'Pixel-8', device: 'br-lan' }, mac: 'd4:3a:2c:6e:55:18',
	});
	eq(E.hotplug_event('dhcp', { ACTION: 'add', MACADDR: '24:6f:28:3f:2a:9b', IPADDR: '192.168.30.44' }, NOW).key,
		'events.dhcp.lease-unnamed');
	eq(E.hotplug_event('dhcp', { ACTION: 'update', MACADDR: '24:6f:28:3f:2a:9b' }, NOW), null, 'renewal');
	eq(E.hotplug_event('dhcp', { ACTION: 'remove', MACADDR: '24:6f:28:3f:2a:9b' }, NOW), null, 'expiry');
	eq(E.hotplug_event('dhcp', { ACTION: 'add', MACADDR: 'junk' }, NOW), null);
});

test('net hotplug', () => {
	eq(E.hotplug_event('net', { ACTION: 'add', INTERFACE: 'eth2' }, NOW), {
		ts: NOW, type: 'device', severity: 'info', key: 'events.net.added', params: { device: 'eth2' },
	});
	eq(E.hotplug_event('net', { ACTION: 'remove', INTERFACE: 'usb0' }, NOW).key, 'events.net.removed');

	for (let d in ['lo', 'ifb4eth1', 'veth0', 'dummy0', 'mon.phy0'])
		eq(E.hotplug_event('net', { ACTION: 'add', INTERFACE: d }, NOW), null, d);

	eq(E.hotplug_event('net', { ACTION: 'move', INTERFACE: 'eth2' }, NOW), null);
	eq(E.hotplug_event('usb', { ACTION: 'add' }, NOW), null, 'other subsystems');
});

/* ── safe apply ──────────────────────────────────────────────────────── */

test('apply transitions', () => {
	const idle = { state: 'idle', labels: {} };
	const confirming = { state: 'confirming', changes: 3, timeout: 60, labels: {} };

	eq(E.apply_events(idle, confirming, NOW), [
		{ ts: NOW, type: 'apply', severity: 'info', key: 'events.apply.started', params: { changes: 3, timeout: 60 } },
	]);
	eq(E.apply_events(confirming, confirming, NOW), [], 'status polls');
	eq(E.apply_events(idle, { state: 'idle', labels: { a: {} } }, NOW), [], 'stage');

	const kept = { state: 'idle', last: { outcome: 'kept', at: NOW + 20, changes: 3 } };

	eq(E.apply_events(confirming, kept, NOW + 21), [
		{ ts: NOW + 20, type: 'apply', severity: 'success', key: 'events.apply.kept', params: { changes: 3 } },
	]);
	eq(E.apply_events(kept, kept, NOW + 30), [], 'same last, no new event');

	const rb = { state: 'idle', last: { outcome: 'rolled-back', at: NOW + 40, changes: 1, reason: 'check:dns' } };

	eq(E.apply_events(confirming, rb, NOW), [
		{ ts: NOW + 40, type: 'apply', severity: 'warning', key: 'events.apply.rolled-back.one', params: { changes: 1, reason: 'check:dns' } },
	]);
	eq(E.apply_events(confirming, { state: 'idle', last: { outcome: 'reverted', at: NOW, changes: 1 } }, NOW)[0].key, 'events.apply.reverted.one');
	eq(E.apply_events(confirming, { state: 'idle', last: { outcome: 'kept', at: NOW, changes: 4 } }, NOW)[0].key, 'events.apply.kept', '4 changes');
	eq(E.apply_events(confirming, { state: 'idle', last: { outcome: 'kept', at: NOW, changes: 4, labels: ['Internet', 'DNS'] } }, NOW)[0],
		{ ts: NOW, type: 'apply', severity: 'success', key: 'events.apply.kept.labels', params: { changes: 4, what: 'Internet, DNS' } }, 'named');
	eq(E.apply_events({ state: 'idle' }, { state: 'confirming', owner: 's1', changes: 2, timeout: 60, labels: { s1: { a: 'DNS', b: 'DNS', c: 'Wi-Fi' } } }, NOW)[0].params.what,
		'DNS, Wi-Fi', 'started names each label once');
	eq(E.apply_events(confirming, { state: 'idle', last: { outcome: 'failed', at: NOW, changes: 1, reason: 'lost' } }, NOW)[0].severity, 'error');

	// Kept, then a new apply that is kept in the same second: both outcomes count.
	eq(length(E.apply_events(kept, { state: 'idle', last: { outcome: 'reverted', at: NOW + 20, changes: 3 } }, NOW)), 1);
	eq(E.apply_events(null, null, NOW), []);
});

/* ── logd ────────────────────────────────────────────────────────────── */

const MS = (s) => s * 1000;

test('log time stamps', () => {
	eq(E.log_ts(1795350000123), 1795350000);
	eq(E.log_ts(1795350000), 1795350000);
	eq(E.log_ts(null), null);
});

test('firewall lines', () => {
	eq(E.parse_line('drop wan in: IN=eth1 OUT= MAC=52:54:00:12:34:57:52:55:0a:00:02:02:08:00 SRC=45.9.20.4 DST=84.12.53.201 LEN=60 TOS=0x00 PREC=0x00 TTL=50 ID=1 DF PROTO=TCP SPT=48122 DPT=23 WINDOW=64240 RES=0x00 SYN URGP=0', NOW), {
		ts: NOW, type: 'firewall-block', severity: 'warning', key: 'events.firewall.blocked-one',
		params: { src: '45.9.20.4', proto: 'tcp', zone: 'wan', action: 'drop', port: 23 }, count: 1,
	});

	const r = E.parse_line('reject wan in: IN=eth1 OUT= SRC=2001:db8::7 DST=2001:db8::1 LEN=64 PROTO=ICMPv6 TYPE=128 CODE=0', NOW);

	eq([r.params.src, r.params.proto, r.params.action, r.params.port], ['2001:db8::7', 'icmpv6', 'reject', null]);
	eq(r.key, 'events.firewall.blocked-any-one');
	eq(E.parse_line('kernel: something else SRC=nothing', NOW), null);
});

test('mwan3 lines', () => {
	eq(E.parse_line('mwan3track[2711]: Interface wan (eth1) is offline', NOW), {
		ts: NOW, type: 'wan-failover', severity: 'warning', key: 'events.wan.offline',
		params: { iface: 'wan', device: 'eth1' }, iface: 'wan',
	});
	eq(E.parse_line('mwan3track[2711]: Interface wan (eth1) is online', NOW).key, 'events.wan.online');
	eq(E.parse_line('mwan3track[2711]: Check (ping) failed for target "1.1.1.1" on interface wan (eth1)', NOW), null);

	eq(E.parse_line('hostapd: phy1-ap0: AP-STA-CONNECTED 3c:22:fb:90:11:ae auth_alg=sae', NOW), null);
	eq(E.parse_line('dnsmasq-dhcp[1873]: DHCPACK(br-lan) 192.168.1.61 d4:3a:2c:6e:55:18 Pixel-8', NOW), null);
	eq(E.parse_line(null, NOW), null);
});

test('parse_log: ids, order and grouped firewall blocks', () => {
	const fw = (id, t, src, port) => ({ id, time: MS(t), priority: 4, source: 0,
		msg: `drop wan in: IN=eth1 OUT= SRC=${src} DST=84.12.53.201 LEN=60 PROTO=TCP SPT=48122 DPT=${port} WINDOW=1` });
	const reply = { log: [
		{ id: 10, time: MS(NOW), msg: 'netifd: wan (2711): udhcpc: sending renew' },
		fw(11, NOW + 1, '45.9.20.4', 23),
		fw(12, NOW + 4, '45.9.20.4', 23),
		{ id: 13, time: MS(NOW + 5), msg: 'mwan3track[1]: Interface wan (eth1) is offline' },
		fw(14, NOW + 7, '45.9.20.4', 23),
		fw(15, NOW + 8, '45.9.20.4', 22),
		fw(16, NOW + 9 + E.FIREWALL_WINDOW, '45.9.20.4', 23),
	] };
	const out = E.parse_log(reply);

	eq(map(out, (e) => e.id), ['l11', 'l13', 'l15', 'l16']);
	eq([out[0].count, out[0].params.count, out[0].ts, out[0].key], [3, 3, NOW + 7, 'events.firewall.blocked'], 'three attempts → one event');
	eq([out[2].count, out[2].params.count, out[2].key], [null, 1, 'events.firewall.blocked-one'], 'other port');
	eq(out[3].params.count, 1, 'outside the window: a new event');
	eq(E.parse_log(null), []);
	eq(E.parse_log({ log: 'x' }), []);
});

/* ── query, select, summary ──────────────────────────────────────────── */

test('query validation', () => {
	eq(E.query({}), { types: null, client: null, since: null, limit: E.DEFAULT_LIMIT });
	eq(E.query({ type: ['dhcp', 'update'], client: 'D4:3A:2C:6E:55:18', since: NOW, limit: 20 }),
		{ types: ['dhcp', 'update'], client: 'd4:3a:2c:6e:55:18', since: NOW, limit: 20 });
	eq(E.query({ type: 'apply' }).types, ['apply']);
	eq(E.query({ type: [] }).types, null, 'empty list = all');
	eq(E.query({ type: ['dhcp', 'nope'], client: 'x', since: -1, limit: 501 }), { fields: {
		'type.1': 'bad-value', client: 'bad-value', since: 'bad-value', limit: 'out-of-range',
	} });
	eq(E.query({ type: 'nope' }).fields, { type: 'bad-value' });
	eq(E.query({ since: '5' }).fields, { since: 'bad-value' });
});

const SAMPLE = [
	{ id: 'r00000001', ts: NOW - 90000, type: 'apply', severity: 'success', key: 'events.apply.kept', params: { changes: 1 } },
	{ id: 'r00000002', ts: NOW - 300, type: 'wan-failover', severity: 'warning', key: 'events.wan.offline', params: { iface: 'wan' }, iface: 'wan' },
	{ id: 'r00000003', ts: NOW - 200, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease', params: { mac: 'd4:3a:2c:6e:55:18', ip: '192.168.1.61' }, mac: 'd4:3a:2c:6e:55:18' },
	{ id: 'l42', ts: NOW - 200, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease', params: { mac: '3c:22:fb:90:11:ae', ip: '192.168.1.62' }, mac: '3c:22:fb:90:11:ae' },
	{ id: 'r00000004', ts: NOW - 100, type: 'update', severity: 'info', key: 'events.update.available', params: { version: '25.12.1' } },
	{ id: 'r00000005', ts: NOW - 50, type: 'firewall-block', severity: 'warning', key: 'events.firewall.blocked', params: { src: '45.9.20.4', port: 23, count: 3 }, count: 3 },
];

test('select: filters, newest first, limit', () => {
	eq(map(E.select(SAMPLE, E.query({})).events, (e) => e.id), ['r00000005', 'r00000004', 'r00000003', 'l42', 'r00000002', 'r00000001']);
	eq(map(E.select(SAMPLE, E.query({ type: ['dhcp', 'update'] })).events, (e) => e.id), ['r00000004', 'r00000003', 'l42']);
	eq(map(E.select(SAMPLE, E.query({ client: '3C:22:FB:90:11:AE' })).events, (e) => e.id), ['l42']);
	eq(map(E.select(SAMPLE, E.query({ since: NOW - 150 })).events, (e) => e.id), ['r00000005', 'r00000004']);

	const r = E.select(SAMPLE, E.query({ limit: 2 }));

	eq([length(r.events), r.more], [2, true]);
	eq(E.select(SAMPLE, E.query({ limit: 6 })).more, false);
});

test('summary for the dashboard', () => {
	const s = E.summary(SAMPLE, NOW - E.SUMMARY_WINDOW);

	eq([s.since, s.total], [NOW - E.SUMMARY_WINDOW, 5]);
	eq(s.by_type, { 'wan-failover': 1, dhcp: 2, update: 1, 'firewall-block': 1 });
	eq(s.by_severity, { warning: 2, info: 3 });
	eq(map(s.alerts, (e) => e.id), ['r00000004', 'r00000002'], 'updates and warnings, not firewall blocks');
	eq(E.summary([], NOW), { since: NOW, total: 0, by_type: {}, by_severity: {}, alerts: [] });
});

/* ── ring buffer ─────────────────────────────────────────────────────── */

const DIR = '/tmp/orbo/events';
const lease = (i) => ({ type: 'dhcp', key: 'events.dhcp.lease', params: { ip: `192.168.1.${i % 250}`, name: `device-${i}` }, mac: '24:6f:28:3f:2a:9b' });

test('record assigns increasing ids, under the lock, in a private directory', () => {
	const F = memfs(), log = EL.create(F, DIR);

	const a = log.record(lease(1), NOW), b = log.record({ ...lease(2), ts: NOW - 5, id: 'forged' }, NOW);

	eq([a.id, b.id], ['r00000001', 'r00000002']);
	eq([a.ts, b.ts], [NOW, NOW - 5], 'ts defaults to now');
	eq(F.dirs[DIR], 0700);
	eq(F.perms[`${DIR}/log`], 0600);
	eq(F.locks, ['x', 'u', 'x', 'u']);
	eq(F.held, 0, 'lock released');
	eq(trim(F.files[`${DIR}/seq`]), '2');
	eq(map(log.read(), (e) => e.id), ['r00000001', 'r00000002']);
	eq(F.locks[4], 's', 'readers take a shared lock');
});

test('record refuses invalid events and never throws', () => {
	const F = memfs(), log = EL.create(F, DIR);

	eq(log.record({ type: 'bogus', key: 'events.x' }, NOW), null);
	eq(log.record(null, NOW), null);
	eq(log.read(), [], 'nothing stored, no directory yet');

	F.fail_open[`${DIR}/log`] = true;
	eq(log.record(lease(1), NOW), null, 'unwritable segment');
	eq(F.held, 0, 'lock released after a failure');
});

test('the buffer stays bounded and keeps the newest events', () => {
	const F = memfs(), log = EL.create(F, DIR, { segment: 4096 });

	for (let i = 1; i <= 500; i++)
		log.record(lease(i), NOW + i);

	const cur = length(F.files[`${DIR}/log`]), old = length(F.files[`${DIR}/log.1`]);

	ok(cur <= 4096 && old <= 4096, `each segment ≤ 4096 bytes (${cur}, ${old})`);
	eq(log.size(), cur + old);

	const all = log.read();

	ok(length(all) > 20 && length(all) < 100, `a bounded number of events (${length(all)})`);
	eq(all[length(all) - 1].id, sprintf('r%08x', 500), 'newest kept');
	eq(all[length(all) - 1].params.name, 'device-500');

	let ordered = true;

	for (let i = 1; i < length(all); i++)
		if (all[i].id <= all[i - 1].id)
			ordered = false;

	ok(ordered, 'oldest first, no duplicates across segments');
	eq(F.held, 0);
});

test('a torn line (writer killed mid-write) loses only itself', () => {
	const F = memfs(), log = EL.create(F, DIR);

	log.record(lease(1), NOW);
	F.files[`${DIR}/log`] += '{"id":"r00000002","ts":179';
	log.record(lease(3), NOW);

	eq(map(log.read(), (e) => e.params.name), ['device-1', 'device-3']);
	ok(index(F.files[`${DIR}/log`], 'device-3') > 0, 'later line is written');
});

test('default store: 2 × 32 KiB in /tmp/orbo/events', () => {
	eq([EL.DIR, EL.SEGMENT], ['/tmp/orbo/events', 32768]);
	eq(EL.create(memfs()).dir, '/tmp/orbo/events');
});

test('a file system without stat or lock (other tests\' stub) records nothing quietly', () => {
	const log = EL.create({ open: () => null, readfile: () => null }, DIR);

	eq(log.record(lease(1), NOW), null);
	eq(log.read(), []);
	eq(log.size(), 0);
});

/* ── the scripts that use them compile against the real modules' names ── */

test('orbo-event and orbo-events.uc load', () => {
	const here = sourcepath(0, true);

	ok(type(loadfile(here + '/../../libexec/orbo-event')) == 'function', 'libexec/orbo-event');
	ok(type(loadfile(here + '/../../ucode/orbo-events.uc')) == 'function', 'ucode/orbo-events.uc');
});

done();
