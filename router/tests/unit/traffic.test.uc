// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of the traffic counter logic (router/lib/orbo/traffic.uc, #41): ring buffers,
// accumulators, deltas, aggregation, parsers and the summary/series views.

'use strict';

import { test, eq, ok, done } from 't';
import * as T from 'orbo.traffic';

const UTC = (t) => 0;
const CET = (t) => 3600;
const GB = 1000000000;

/* ── arithmetic ──────────────────────────────────────────────────────── */

test('divide keeps the total exact', () => {
	eq(T.divide(10, [1, 1, 1]), [3, 3, 4]);
	eq(T.divide(100, [30, 60]), [33, 67]);
	eq(T.divide(7, [0, 0]), [0, 7]);
	eq(T.divide(0, [5]), [0]);
});

test('spread over bucket boundaries', () => {
	eq(T.spread(60, 120, 60), [[60, 60]]);
	eq(T.spread(90, 150, 60), [[60, 30], [120, 30]]);
	eq(T.spread(3500, 3700, 3600), [[0, 100], [3600, 100]]);
	eq(T.spread(100, 100, 60), []);
});

/* ── ring buffers ────────────────────────────────────────────────────── */

test('ring put, read and wrap around', () => {
	const r = T.ring_new('m1');

	ok(T.ring_put(r, 600, 't', 5, 1));
	ok(T.ring_put(r, 600, 't', 5, 1));
	eq(T.ring_at(r, 600, 't'), [10, 2]);
	eq(r.head, 600);

	// One full day later the same slot is reused: the old value is gone.
	ok(T.ring_put(r, 600 + 86400, 't', 1, 0));
	eq(T.ring_at(r, 600 + 86400, 't'), [1, 0]);
	eq(T.ring_at(r, 600, 't'), [0, 0], 'outside the ring');

	// Older than the ring: dropped.
	ok(!T.ring_put(r, 600, 't', 1, 1));
	eq(T.ring_at(r, 660, 't'), [0, 0]);
});

test('advancing zeroes skipped slots', () => {
	const r = T.ring_new('m5');

	T.ring_put(r, 0, 'c:A', 1, 1);
	T.ring_put(r, 300, 'c:A', 2, 2);
	T.ring_put(r, 300 * 288, 'c:A', 3, 3);	// slot of bucket 0 again
	eq(T.ring_at(r, 300 * 288, 'c:A'), [3, 3]);
	eq(T.ring_at(r, 0, 'c:A'), [0, 0], 'bucket 0 is older than 24 h now');
	eq(T.ring_at(r, 300, 'c:A'), [2, 2], 'bucket 300 is still in');
	T.ring_put(r, 300 * 289, 'c:A', 0, 0);
	eq(r.s['c:A'].d[1], 0, 'slot of bucket 300 was cleared when reused');

	// A jump of more than a whole ring clears everything.
	T.ring_put(r, 300 * 2000, 'c:B', 1, 0);
	eq(T.ring_at(r, 300 * 289, 'c:A'), [0, 0]);
	T.ring_prune(r);
	eq(keys(r.s), ['c:B']);
});

test('series totals stay exact through puts, wrap-arounds and jumps', () => {
	const r = T.ring_new('m5');
	let seed = 7;
	const rnd = (n) => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
	let b = 0;

	for (let i = 0; i < 3000; i++) {
		b += 300 * (rnd(10) == 0 ? rnd(400) : rnd(2));
		T.ring_put(r, b - 300 * rnd(3), rnd(2) ? 'c:A' : 'c:B', rnd(1000), rnd(100));
	}

	for (let k, s in r.s) {
		let d = 0, u = 0;

		for (let i = 0; i < r.len; i++) {
			d += s.d[i];
			u += s.u[i];
		}

		eq(s.sum, [d, u], k);
		eq(T.range_sum(r, null, k, 0, b), [d, u], `${k} whole ring`);
		eq(T.range_sum(r, null, k, r.head - 10 * 300, r.head), (() => {
			let x = 0, y = 0;

			for (let t = r.head - 10 * 300; t <= r.head; t += 300) {
				const v = T.ring_at(r, t, k);

				x += v[0];
				y += v[1];
			}

			return [x, y];
		})(), `${k} short range`);
	}

	const old = { ...r.s['c:A'] };

	delete old.sum;
	r.s['c:A'] = old;
	eq(T.ring_check('m5', r).s['c:A'].sum, T.range_sum(r, null, 'c:A', 0, b), 'sum rebuilt when missing');
});

test('ring_check repairs what it reads from disk', () => {
	eq(T.ring_check('h1', null).step, 3600);
	eq(T.ring_check('h1', { step: 60, len: 1440, s: {} }).step, 3600, 'wrong ring');

	const r = T.ring_new('h1');

	r.s.bad = { d: [1], u: [1] };
	T.ring_put(r, 3600, 't', 1, 1);
	eq(keys(T.ring_check('h1', r).s), ['t']);
});

test('accumulators flush closed buckets only', () => {
	const acc = {}, r = T.ring_new('m1');

	T.acc_add(acc, 60, 30, 90, 't', 60, 6);	// half in bucket 0, half in bucket 60
	eq(acc, { '0': { t: [30, 3] }, '60': { t: [30, 3] } });
	eq(T.acc_closed(acc, 60, 100), [0]);
	eq(T.acc_flush(acc, r, 100), 1);
	eq(T.ring_at(r, 0, 't'), [30, 3]);
	eq(keys(acc), ['60']);
	eq(T.value_at(r, acc, 60, 't'), [30, 3], 'open bucket is visible through the accumulator');
	eq(T.acc_flush(acc, r, 130), 1);
	eq(T.ring_at(r, 60, 't'), [30, 3]);
	eq(acc, {});
});

/* ── settings ────────────────────────────────────────────────────────── */

test('settings defaults and limits', () => {
	eq(T.settings(null), { persist: false, save_interval: 3600, db: '/etc/orbo/traffic.json' });
	eq(T.settings({ persist: '1', save_interval: '60', db: '/etc/orbo/t.json' }),
		{ persist: true, save_interval: 3600, db: '/etc/orbo/t.json' }, 'at most once per hour');
	eq(T.settings({ persist: '0', save_interval: '999999' }).save_interval, 86400);
	eq(T.settings({ save_interval: 'x' }).save_interval, 3600);
});

test('the flash file must be a plain file in /etc/orbo', () => {
	for (let db in ['/etc/shadow', '/etc/orbo/../shadow', '/etc/orbo/a/b', '/tmp/x', 'traffic.json',
	                '/etc/orbo/orbo.key', '/etc/orbo/orbo.crt', '/etc/orbo/.hidden', ''])
		eq(T.settings({ db }).db, '/etc/orbo/traffic.json', db);
});

test('save_due: off by default, then at most every save_interval', () => {
	const on = T.settings({ persist: '1' });

	ok(!T.save_due({}, T.settings(null), 10000));
	ok(T.save_due({}, on, 10000), 'never saved');
	ok(!T.save_due({ saved_at: 10000 }, on, 13599));
	ok(T.save_due({ saved_at: 10000 }, on, 13600));
	ok(T.save_due({ saved_at: 20000 }, on, 10000), 'clock went backwards');
});

/* ── parsers ─────────────────────────────────────────────────────────── */

test('parse_arp', () => {
	eq(T.parse_arp(
		'IP address       HW type     Flags       HW address            Mask     Device\n' +
		'192.168.1.42     0x1         0x2         8c:79:f5:1a:22:41     *        br-lan\n' +
		'192.168.1.99     0x1         0x0         00:00:00:00:00:00     *        br-lan\n' +
		'192.168.1.23     0x1         0x2         F0:18:98:4C:9E:10     *        br-lan\n'),
		{ '192.168.1.42': '8C:79:F5:1A:22:41', '192.168.1.23': 'F0:18:98:4C:9E:10' });
	eq(T.parse_arp(null), {});
});

test('parse_nft', () => {
	const doc = { nftables: [
		{ metainfo: { version: '1.1.1' } },
		{ table: { family: 'inet', name: 'orbo' } },
		{ set: { family: 'inet', name: 'wan', table: 'orbo', type: 'ifname', elem: ['eth1', 'pppoe-wan'] } },
		{ set: { family: 'inet', name: 'up4', table: 'orbo', type: 'ipv4_addr', elem: [
			{ elem: { val: '192.168.1.42', timeout: 86400, expires: 86000, counter: { packets: 10, bytes: 1500 } } },
			{ elem: { val: '192.168.1.23', counter: { packets: 1, bytes: 60 } } },
		] } },
		{ set: { family: 'inet', name: 'down4', table: 'orbo', type: 'ipv4_addr', elem: [
			{ elem: { val: '192.168.1.42', counter: { packets: 100, bytes: 150000 } } },
		] } },
		{ set: { family: 'inet', name: 'up6', table: 'orbo', type: 'ipv6_addr' } },
		{ set: { family: 'inet', name: 'down6', table: 'orbo', type: 'ipv6_addr', elem: [
			{ elem: { val: '2a01::42', stmt: [{ counter: { packets: 1, bytes: 99 } }] } },
		] } },
		{ set: { family: 'inet', name: 'up4', table: 'fw4', type: 'ipv4_addr', elem: ['10.0.0.1'] } },
	] };

	eq(T.parse_nft(sprintf('%J', doc)), {
		ok: true,
		wan: ['eth1', 'pppoe-wan'],
		up: { '192.168.1.42': 1500, '192.168.1.23': 60 },
		down: { '192.168.1.42': 150000, '2a01::42': 99 },
	});
	eq(T.parse_nft('Error: No such file or directory').ok, false);
	eq(T.parse_nft('{"nftables":[{"metainfo":{}}]}').ok, false, 'table missing');
});

test('parse_nlbw', () => {
	const doc = {
		columns: ['family', 'mac', 'ip', 'conns', 'rx_bytes', 'rx_pkts', 'tx_bytes', 'tx_pkts'],
		data: [
			[4, '8c:79:f5:1a:22:41', '192.168.1.42', 3, 1000, 1, 10, 1],
			[6, '8c:79:f5:1a:22:41', '2a01::42', 1, 500, 1, 5, 1],
			[4, '00:00:00:00:00:00', '0.0.0.0', 1, 7, 1, 7, 1],
		],
	};

	eq(T.parse_nlbw(sprintf('%J', doc)), { '8C:79:F5:1A:22:41': { d: 1500, u: 15 } });
	eq(T.parse_nlbw('nope'), null);
	eq(T.parse_nlbw('{"columns":["mac"],"data":[]}'), null);
});

test('nft ruleset counts forwarded traffic through WAN devices only', () => {
	const rs = T.nft_ruleset(['eth1', 'wan']);

	ok(index(rs, 'table inet orbo {') >= 0);
	ok(index(rs, 'delete table inet orbo') >= 0, 'reloading replaces the table');
	ok(index(rs, 'elements = { "eth1", "wan" }') >= 0);
	ok(index(rs, 'hook forward') >= 0);
	ok(index(rs, 'oifname @wan update @up4 { ip saddr counter }') >= 0);
	ok(index(rs, 'iifname @wan update @down6 { ip6 daddr counter }') >= 0);
	ok(index(T.nft_ruleset([]), 'elements') < 0, 'no WAN yet: empty set');
	eq(T.nft_wan_update(['eth1']), 'flush set inet orbo wan\nadd element inet orbo wan { "eth1" }\n');
	ok(T.same_set(['b', 'a'], ['a', 'b']));
	ok(!T.same_set(['a'], ['a', 'b']));
});

test('pick_interfaces: up, one per device, WAN = default route', () => {
	const dump = { interface: [
		{ interface: 'guest', up: true, l3_device: 'br-lan.40', route: [] },
		{ interface: 'lan', up: true, l3_device: 'br-lan.1', route: [] },
		{ interface: 'loopback', up: true, l3_device: 'lo', route: [] },
		{ interface: 'wan', up: true, l3_device: 'eth1', route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.0.3.2' }] },
		{ interface: 'wan2', up: false, device: 'lan1', route: [] },
		{ interface: 'wan6', up: true, l3_device: 'eth1', route: [{ target: '::', mask: 0, nexthop: 'fe80::1' }] },
		{ interface: 'evil', up: true, l3_device: '../../etc', route: [] },
	] };
	const i = T.pick_interfaces(dump);

	eq(i, { guest: { dev: 'br-lan.40', role: 'lan' }, lan: { dev: 'br-lan.1', role: 'lan' }, wan: { dev: 'eth1', role: 'wan' } });
	eq(T.wan_devices(i), ['eth1']);
	eq(T.pick_interfaces(null), {});
});

/* ── ingest ──────────────────────────────────────────────────────────── */

const IF = (rx, tx, lrx, ltx) => ({
	wan: { dev: 'eth1', role: 'wan', rx, tx },
	lan: { dev: 'br-lan', role: 'lan', rx: lrx, tx: ltx },
});

test('first sample only sets the base', () => {
	const st = T.ingest(null, { ifaces: IF(1000, 100, 50, 900), raw: { '192.168.1.42': { d: 5, u: 5 } }, src: 'nft' }, 6000);

	eq(st.t, 6000);
	eq(st.acc, { m1: {}, m5: {}, h1: {} });
	eq(st.ifaces.wan, { dev: 'eth1', role: 'wan', rx: 1000, tx: 100 });
	eq(st.raw, { '192.168.1.42': { d: 5, u: 5 } });
	eq(st.since, null);
});

test('deltas are spread over the minutes they cover, from the user point of view', () => {
	let st = T.ingest(null, { ifaces: IF(1000, 100, 50, 900), src: 'none' }, 6030);

	st = T.ingest(st, { ifaces: IF(1600, 220, 170, 1500), src: 'none' }, 6090);

	// wan: down = rx (600), up = tx (120); lan: down = tx (600), up = rx (120). Half per minute.
	eq(st.acc.m1, { '6000': { 'i:wan': [300, 60], 'i:lan': [300, 60], 't': [300, 60] },
	               '6060': { 'i:wan': [300, 60], 'i:lan': [300, 60], 't': [300, 60] } });
	eq(st.acc.m5, { '6000': { 't': [600, 120] } }, 'm5 holds the total and clients only');
	eq(st.acc.h1, { '3600': { 'i:wan': [600, 120], 'i:lan': [600, 120], 't': [600, 120] } });
	eq(st.since, 6000);
});

test('counter resets, device changes, gaps and clock jumps', () => {
	let st = T.ingest(null, { ifaces: IF(1000, 100, 0, 0), src: 'none' }, 6000);

	st = T.ingest(st, { ifaces: IF(300, 50, 0, 0), src: 'none' }, 6060);
	eq(st.acc.m1['6000']['i:wan'], [300, 50], 'smaller counter: restarted from zero');

	st = T.ingest(st, { ifaces: { wan: { dev: 'pppoe-wan', role: 'wan', rx: 9999, tx: 9999 } }, src: 'none' }, 6120);
	eq(st.acc.m1['6060'], null, 'new device: re-based, no delta');

	st = T.ingest(st, { ifaces: { wan: { dev: 'pppoe-wan', role: 'wan', rx: 99999, tx: 99999 } }, src: 'none' }, 6120 + T.MAX_GAP + 1);
	eq(length(st.acc.m1), 1, 'long gap: re-based');
	eq(st.ifaces.wan.rx, 99999);

	st = T.ingest(st, { ifaces: { wan: { dev: 'pppoe-wan', role: 'wan', rx: 100000, tx: 100000 } }, src: 'none' }, 6000);
	eq(length(st.acc.m1), 1, 'clock went backwards: re-based');
});

test('implausible deltas only re-base (#214)', () => {
	let st = T.ingest(null, { ifaces: IF(1000, 100, 0, 0), src: 'none' }, 6000);

	// 13 Gbit/s over a minute on the Wi-Fi uplink: a glitch, not traffic.
	st = T.ingest(st, { ifaces: IF(1000 + 97500000000, 200, 0, 0), src: 'none' }, 6060);
	eq(st.acc.m1['6000'], null, 'over MAX_RATE: dropped');
	eq(st.ifaces.wan.rx, 1000 + 97500000000, 'and re-based');

	st = T.ingest(st, { ifaces: IF(1000 + 97500000000 + 600, 300, 0, 0), src: 'none' }, 6120);
	eq(st.acc.m1['6060']['i:wan'], [600, 100], 'next minute counts again');

	// With the link speed: 100 Mbit/s for 60 s is at most 825 MB with the margin.
	const W = (rx, speed) => ({ wan: { dev: 'eth1', role: 'wan', rx, tx: 0, speed } });

	st = T.ingest(null, { ifaces: W(0, 100), src: 'none' }, 6000);
	st = T.ingest(st, { ifaces: W(900000000, 100), src: 'none' }, 6060);
	eq(st.acc.m1['6000'], null, 'over the link speed: dropped');
	st = T.ingest(st, { ifaces: W(900000000 + 700000000, 100), src: 'none' }, 6120);
	eq(st.acc.m1['6060']['i:wan'], [700000000, 0], 'under it: counted');
});

test('client deltas per raw counter, summed per client', () => {
	const ids = { '192.168.1.42': '8C:79:F5:1A:22:41', '2a01::42': '8C:79:F5:1A:22:41' };
	const meta = { '8C:79:F5:1A:22:41': { mac: '8C:79:F5:1A:22:41', ip: '192.168.1.42' } };
	let st = T.ingest(null, { raw: { '192.168.1.42': { d: 100, u: 10 } }, ids, meta, src: 'nft' }, 6000);

	// A new IPv6 address appears (counts from zero), the IPv4 element was reloaded (smaller).
	st = T.ingest(st, { raw: { '192.168.1.42': { d: 40, u: 4 }, '2a01::42': { d: 7, u: 1 }, '192.168.1.99': { d: 3, u: 3 } },
		ids, meta, src: 'nft' }, 6060);
	eq(st.acc.m5['6000'], { 'c:8C:79:F5:1A:22:41': [47, 5], 'c:192.168.1.99': [3, 3] });
	eq(st.acc.m1, {}, 'no client data at 1-minute resolution');
	eq(st.meta['8C:79:F5:1A:22:41'], { mac: '8C:79:F5:1A:22:41', ip: '192.168.1.42', seen: 6060 });
	eq(st.meta['192.168.1.99'], { seen: 6060 });

	// Switching to nlbwmon: unrelated counters, re-based.
	st = T.ingest(st, { raw: { 'nlbw:8C:79:F5:1A:22:41': { d: 5000, u: 5000 } }, ids: { 'nlbw:8C:79:F5:1A:22:41': '8C:79:F5:1A:22:41' }, src: 'nlbwmon' }, 6120);
	eq(st.acc.m5['6000']['c:8C:79:F5:1A:22:41'], [47, 5]);
	eq(st.src, 'nlbwmon');
});

test('speed now per client: the last sample, not the sliding 24-hour sum (#316)', () => {
	const ids = { '192.168.1.42': 'AA:BB:CC:00:00:01', '192.168.1.43': 'AA:BB:CC:00:00:02' };
	const meta = { 'AA:BB:CC:00:00:01': { mac: 'AA:BB:CC:00:00:01' }, 'AA:BB:CC:00:00:02': { mac: 'AA:BB:CC:00:00:02' } };
	const R = (a, b) => ({ '192.168.1.42': { d: a, u: a / 10 }, '192.168.1.43': { d: b, u: 0 } });
	let st = T.ingest(null, { raw: R(0, 0), ids, meta, src: 'nft' }, 6000);

	eq(st.last, null, 'first sample: no rate yet');
	st = T.ingest(st, { raw: R(600000, 6000), ids, meta, src: 'nft' }, 6060);
	st = T.ingest(st, { raw: R(1200000, 6000), ids, meta, src: 'nft' }, 6120);
	eq(st.last, { t0: 6060, c: { 'AA:BB:CC:00:00:01': [600000, 60000] } });

	const by = (s) => {
		const o = {};
		for (let c in s.clients)
			o[c.id] = c.rate;
		return o;
	};
	const s = T.summary(st, {}, 6130, { limit: 0 }, UTC);

	eq(by(s), { 'AA:BB:CC:00:00:01': { down: 10000, up: 1000 }, 'AA:BB:CC:00:00:02': { down: 0, up: 0 } },
		'bytes/s over the last minute; idle in it: 0');
	eq(by(T.summary(st, {}, 6120 + 151, { limit: 0 }, UTC)), { 'AA:BB:CC:00:00:01': null, 'AA:BB:CC:00:00:02': null },
		'stale sample: no rate');

	// A re-based sample (source changed) has no rate; a broken saved field is dropped.
	st = T.ingest(st, { raw: { 'nlbw:AA:BB:CC:00:00:01': { d: 1, u: 1 } }, ids: {}, src: 'nlbwmon' }, 6180);
	eq(st.last, null);
	eq(T.check_state({ v: 1, last: { t0: 'x', c: {} } }).last, null);
});

test('at most MAX_CLIENTS client series', () => {
	let st = T.empty_state();

	for (let i = 0; i < T.MAX_CLIENTS; i++)
		st.meta[`10.0.${i >> 8}.${i & 255}`] = {};

	st = T.ingest(st, { raw: { '10.9.9.9': { d: 1, u: 1 } }, src: 'none' }, 6000);
	st = T.ingest(st, { raw: { '10.9.9.9': { d: 9, u: 9 } }, src: 'none' }, 6060);
	eq(st.acc.m5, {});

	T.prune_meta(st, {});
	eq(length(st.meta), 0, 'metadata of clients without data is dropped');
});

/* ── views ───────────────────────────────────────────────────────────── */

/** A day of constant traffic: 1 MB down / 0.1 MB up per minute on wan, 6 clients at 5-minute resolution. */
function day_of_traffic(now) {
	const rings = { m1: T.ring_new('m1'), m5: T.ring_new('m5'), h1: T.ring_new('h1') };
	const st = T.empty_state();

	st.t = now;
	st.src = 'nft';
	st.since = now - 40 * 86400;
	st.ifaces = { wan: { dev: 'eth1', role: 'wan', rx: 0, tx: 0 }, lan: { dev: 'br-lan', role: 'lan', rx: 0, tx: 0 } };

	for (let b = now - now % 60 - 1440 * 60; b < now - now % 60; b += 60) {
		T.ring_put(rings.m1, b, 't', 1000000, 100000);
		T.ring_put(rings.m1, b, 'i:wan', 1000000, 100000);
		T.ring_put(rings.m1, b, 'i:lan', 900000, 90000);
	}

	for (let b = now - now % 300 - 288 * 300; b < now - now % 300; b += 300)
		for (let i = 1; i <= 6; i++)
			T.ring_put(rings.m5, b, `c:client${i}`, i * 1000, i * 100);

	// 40 days of hourly totals: 3600 bytes per hour, busiest hour 10 h ago.
	for (let b = now - now % 3600 - 960 * 3600; b < now - now % 3600; b += 3600) {
		T.ring_put(rings.h1, b, 't', 3000, 600);
		T.ring_put(rings.h1, b, 'c:client1', 30, 6);
	}

	T.ring_put(rings.h1, now - now % 3600 - 10 * 3600, 't', 100000, 0);

	return [st, rings];
}

test('series_query validation and defaults', () => {
	eq(T.series_query({}), [{ scope: 'total', id: null, range: '24h', step: 3600 }, null]);
	eq(T.series_query({ scope: 'interface', id: 'wan', range: '1h' }), [{ scope: 'interface', id: 'wan', range: '1h', step: 60 }, null]);
	eq(T.series_query({ scope: 'client', id: 'x', range: '1h' })[0].step, 300);
	eq(T.series_query({ scope: 'client', id: 'x', range: '30d', step: 0 })[0].step, 86400);
	eq(T.series_query({ scope: 'client', id: 'x', range: '24h', step: 60 }), [null, { step: 'bad-value' }], 'no minute data for clients');
	eq(T.series_query({ scope: 'interface' }), [null, { id: 'required' }]);
	eq(T.series_query({ scope: 'all', range: '1y' }), [null, { scope: 'bad-value', range: 'bad-value', id: 'required' }]);
	eq(T.series_query({ range: '30d', step: 60 }), [null, { step: 'bad-value' }]);
	eq(map([{}, { range: '1h' }, { scope: 'client', id: 'x', range: '24h', step: 300 }, { range: '30d', step: 3600 },
	        { scope: 'interface', id: 'wan', range: '30d' }], (q) => T.series_ring(T.series_query(q)[0])),
		['m1', 'm1', 'm5', 'h1', 'h1']);
});

test('series at every resolution', () => {
	const now = 1795350000 + 1234;	// 40 days into a busy ring
	const D = day_of_traffic(now), st = D[0], rings = D[1];
	const q = (x) => T.series_query(x)[0];

	let s = T.series(st, rings, q({ scope: 'interface', id: 'wan', range: '1h' }), now, UTC);

	eq(length(s.down), 60);
	eq(s.start, now - now % 60 - 59 * 60);
	eq(s.down[0], 1000000);
	eq(s.down[59], 0, 'current minute is still open and empty');

	s = T.series(st, rings, q({ range: '24h' }), now, UTC);
	eq(length(s.down), 24);
	eq(s.down[0], 60000000, 'hourly from minute data');
	eq(s.up[0], 6000000);

	s = T.series(st, rings, q({ scope: 'client', id: 'client3', range: '24h', step: 300 }), now, UTC);
	eq(length(s.down), 288);
	eq(s.down[0], 3000);

	s = T.series(st, rings, q({ range: '30d', step: 3600 }), now, UTC);
	eq(length(s.down), 720);
	eq(s.down[0], 3000);
	eq(s.down[719 - 10], 103000, 'the busy hour');

	s = T.series(st, rings, q({ scope: 'client', id: 'client1', range: '30d' }), now, UTC);
	eq(length(s.down), 30);
	eq(s.start % 86400, 0, 'UTC midnight');
	eq(s.down[10], 30 * 24, 'a full day of hours');

	const c = T.series(st, rings, q({ scope: 'client', id: 'client1', range: '30d' }), now, CET);

	eq(c.start % 86400, 86400 - 3600, 'local midnight in UTC+1');

	s = T.series(st, rings, q({ scope: 'client', id: 'nobody', range: '24h' }), now, UTC);
	eq(s.down[3], 0, 'unknown id: zeros');
});

test('summary: totals, busiest hour and day, top clients', () => {
	const now = 1795350000 + 1234;
	const D = day_of_traffic(now), st = D[0], rings = D[1];

	// The open minute holds 5 kB so far.
	st.acc.m1[`${now - now % 60}`] = { t: [5000, 0] };

	const s = T.summary(st, rings, now, { limit: 3 }, UTC);

	eq(s.source, 'nft');
	eq(s.since, now - 40 * 86400);
	eq(s.rate, { down: int(1000000 / 60), up: int(100000 / 60) });
	ok(s.day.down >= 1439 * 1000000 && s.day.down <= 1440 * 1000000 + 5000, 'about 24 h of minutes');
	eq(s.day.busiest_hour, { start: now - now % 3600 - 10 * 3600, down: 103000, up: 600 });
	eq(s.month.days, 30);
	eq(s.month.busiest_day.down, 3000 * 24, 'the busy hour is today, which never counts as busiest');
	eq(s.clients_total, 6);
	eq(map(s.clients, (c) => c.id), ['client6', 'client5', 'client4']);
	ok(s.clients[0].day.down >= 287 * 6000);
	eq(map(s.interfaces, (i) => [i.name, i.role, i.device]), [['lan', 'lan', 'br-lan'], ['wan', 'wan', 'eth1']]);
	eq(length(T.summary(st, rings, now, { limit: 0 }, UTC).clients), 6, 'limit 0 = all');
});

test('summary of an empty state', () => {
	const s = T.summary(null, {}, 6000, null, UTC);

	eq(s.rate, { down: 0, up: 0 });
	eq(s.day, { down: 0, up: 0 });
	eq(s.month, { down: 0, up: 0, days: 0 });
	eq(s.clients, []);
	eq(s.interfaces, []);
	eq(s.source, 'none');
});

test('snapshot folds pending hours into the saved ring', () => {
	const st = T.empty_state();
	const h1 = T.ring_new('h1');

	T.ring_put(h1, 3600, 't', 1, 1);
	st.acc.h1 = { '7200': { t: [5, 5] } };
	st.since = 3600;

	const snap = T.snapshot(st, h1, 7300);

	eq(snap.saved_at, 7300);
	eq(snap.since, 3600);
	eq(T.ring_at(snap.h1, 7200, 't'), [5, 5]);
	eq(T.ring_at(h1, 7200, 't'), [0, 0], 'the RAM ring is not changed');
});

test('end to end: ingest, flush, read back', () => {
	const rings = { m1: T.ring_new('m1'), m5: T.ring_new('m5'), h1: T.ring_new('h1') };
	let st = null, rx = 0, tx = 0;

	for (let t = 7200; t <= 7200 + 7200; t += 60) {
		st = T.ingest(st, { ifaces: { wan: { dev: 'eth1', role: 'wan', rx, tx } }, src: 'none' }, t);
		rx += 6000;
		tx += 600;

		for (let n, r in rings)
			T.acc_flush(st.acc[n], r, t);
	}

	const s = T.summary(st, rings, 7200 + 7200, null, UTC);

	eq(s.day, { down: 120 * 6000, up: 120 * 600, busiest_hour: { start: 7200, down: 60 * 6000, up: 60 * 600 } });
	eq(s.rate, { down: 100, up: 10 });

	const h = T.series(st, rings, T.series_query({ range: '24h' })[0], 7200 + 7200, UTC);

	eq([h.down[21], h.down[22], h.down[23]], [60 * 6000, 60 * 6000, 0], 'two full hours, the open one is empty');
});

done();
