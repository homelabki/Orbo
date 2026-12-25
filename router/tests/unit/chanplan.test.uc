// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Channel plan across the user's own access points (#356, router/lib/orbo/chanplan.uc): what the driver
// allows, the suggestions, the checks of what is received, and the orders.

'use strict';

import { test, eq, ok, done } from 't';
import * as P from 'orbo.chanplan';
import * as W from 'orbo.wifi';
import * as U from 'orbo.uciops';

const copy = (v) => json(sprintf('%J', v));
const EU5 = [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140];
const US5 = [...EU5, 144, 149, 153, 157, 161, 165];
const G2 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13];
const PSC = [1, 5, 9, 13, 17, 21, 25, 29, 33, 37, 41, 45, 49, 53, 57, 61, 65, 69, 73, 77, 81, 85, 89, 93];

const freqs = (band, list, flags) => map(list, (c) => ({ channel: c, mhz: W.freq(band, c), restricted: false, ...(flags?.[c] ? { flags: flags[c] } : {}) }));
const mac = (n) => sprintf('02:00:00:00:00:%02X', n);

/** Radio `n` (its BSSID), heard by the others as `hears`: { <other n>: dBm }. */
function radio(n, band, channel, width, hears, extra) {
	return {
		radio: band == '2g' ? 'radio0' : 'radio1', band, channel, width,
		widths: band == '2g' ? [20, 40] : [20, 40, 80, 160],
		chans: map(band == '2g' ? G2 : band == '6g' ? PSC : EU5, (c) => [c, 320]),
		powers: map(split(sprintf('%20s', ''), ''), (x, i) => i + 1),
		own: [mac(n)],
		nets: map(keys(hears ?? {}), (k) => [mac(+k), 1, 20, 0, hears[k]]),
		power: 20, age: 10,
		...(extra ?? {}),
	};
}

const routers = (list) => map(list, (r, i) => ({ name: `R${i}`, radios: type(r) == 'array' ? r : [r] }));
const after = (r, v) => v.to ? { ...r, channel: v.to.channel ?? r.channel, width: v.to.width ?? r.width, power: v.to.power ?? r.power } : r;

/** The radios after applying the plan, and the plan. */
function run(list) {
	const p = P.plan(routers(list));

	return [map(list, (r, i) => after(r, p[i][0])), map(p, (x) => x[0])];
}

function apart(radios) {
	for (let i, a in radios)
		for (let j, b in radios)
			if (i < j && W.overlap(W.span(a.band, a.channel, a.width), W.span(b.band, b.channel, b.width)))
				return false;

	return true;
}

/* ── what the driver allows ──────────────────────────────────────────── */

test('channels: nothing the regulatory domain forbids, nor wider than it says', () => {
	const f = freqs('5g', EU5, { '40': ['NO_IR'], '44': ['NO_80MHZ', 'NO_160MHZ'], '52': ['NO_160MHZ'], '100': ['NO_HT40+'], '104': ['NO_HE'], '108': ['NO_20MHZ'] });

	f[3].restricted = true; // 48

	const c = P.channels(f, '5g', 'HE');

	eq(slice(c, 0, 4), [[36, 320], [44, 40], [52, 80], [56, 320]]);
	eq(filter(c, (x) => x[0] >= 100 && x[0] < 112), [[100, 20]]);
	ok(length(filter(P.channels(f, '5g', 'VHT'), (x) => x[0] == 104)), 'NO_HE only matters to HE and EHT');
	eq(P.channels(null, '5g', 'HE'), [], 'no list, no channel');

	// A dual-band phy: 2.4 and 6 GHz share numbers.
	const both = [...freqs('2g', [1, 5]), ...freqs('6g', [1, 5], { '5': ['NO_160MHZ'] })];

	eq(P.channels(both, '6g', 'HE'), [[1, 320], [5, 80]]);
	eq(P.channels(both, '2g', 'HE'), [[1, 320], [5, 320]]);
});

const INFO = {
	channel: 36, htmode: 'HE80', txpower: 23, bssid: '02:aa:00:00:00:01',
	htmodes: ['HT20', 'HT40', 'VHT20', 'VHT40', 'VHT80', 'HE20', 'HE40', 'HE80'],
};
const NETIF = { name: 'radio1', band: '5g', htmode: 'HE80', modes: ['ap'] };
const LISTS = { freq: freqs('5g', EU5), power: [{ dbm: 0 }, { dbm: 10 }, { dbm: 23 }] };

test('radio_of: its own widths and powers; links are pinned; an unknown gain leaves power alone', () => {
	const entry = { results: [{ bssid: mac(9), channel: 40, width: 40, sec: -1, signal: -70 }] };
	const r = P.radio_of(NETIF, INFO, LISTS, [INFO.bssid, null, '02:AA:00:00:00:01'], entry, 5);

	eq([r.radio, r.channel, r.width, r.widths, r.power, r.powers], ['radio1', 36, 80, [20, 40, 80], 23, [0, 10, 23]]);
	eq([r.own, r.nets, r.age, r.pinned], [['02:AA:00:00:00:01'], [[mac(9), 40, 40, -1, -70]], 5, null]);
	eq(P.clean([r]), [r], 'what is described is well formed');

	eq(P.radio_of({ ...NETIF, modes: ['ap', 'mesh'] }, INFO, LISTS, [], null, null).pinned, 'mesh');
	eq(P.radio_of({ ...NETIF, modes: ['ap', 'sta'] }, INFO, LISTS, [], null, null).pinned, 'uplink');

	const gain = P.radio_of(NETIF, { ...INFO, txpower_offset: 6 }, LISTS, [], null, null);

	eq([gain.power, gain.powers], [null, []]);
	eq(P.radio_of(NETIF, { ...INFO, channel: null }, LISTS, [], null, null), null);
	eq(P.radio_of(NETIF, INFO, LISTS, [], entry, 90000).age, null, 'a scan of yesterday says nothing');
});

test('clean: only well-formed values come through', () => {
	const r = radio(1, '5g', 36, 80, { '2': -60 });

	eq(P.clean([r]), [r]);
	eq(P.clean('x'), []);
	eq(P.clean([null, 1, { ...r, radio: 'a b' }, { ...r, band: '7g' }, { ...r, channel: '36' }, { ...r, width: 85 }]), []);
	eq(length(P.clean([r, r])), 1, 'one per name');

	const c = P.clean([{ ...r, evil: 1, pinned: 'x', power: 99, powers: ['1', 50, 10], own: ['x'], widths: [80, 7],
		chans: [[36, 80], [36], ['a', 1], [40, 81]], nets: [[mac(1), 36, 80, 0, -50], [mac(1), 36, 80, 0, 5], 'x'] }])[0];

	eq([c.evil, c.pinned, c.power, c.powers, c.own, c.widths, c.chans, length(c.nets)], [null, null, null, [10], [], [80], [[36, 80]], 1]);
	eq(length(P.clean(map([1, 2, 3, 4, 5, 6], (i) => ({ ...r, radio: `radio${i}` })))), 4);
});

/* ── suggestions ─────────────────────────────────────────────────────── */

test('2.4 GHz: three access points on one channel end on 1, 6 and 11, one of them unmoved', () => {
	const r = run([radio(1, '2g', 6, 20, { '2': -60, '3': -60 }), radio(2, '2g', 6, 20, { '1': -60, '3': -60 }), radio(3, '2g', 6, 20, { '1': -60, '2': -60 })]);

	eq(sort(map(r[0], (x) => x.channel), (a, b) => a - b), [1, 6, 11]);
	eq(length(filter(r[1], (v) => !v.to)), 1);
	eq(r[1][0].with, ['R1', 'R2']);
	eq(map(run(r[0])[1], (v) => v.to), [null, null, null], 'then nothing more to do');
});

test('2.4 GHz: 40 MHz and odd channels go', () => {
	eq(run([radio(1, '2g', 1, 40), radio(2, '2g', 9, 20)])[1][0].to, { channel: 1, width: 20 });
	ok(run([radio(1, '2g', 3, 20), radio(2, '2g', 11, 20)])[0][0].channel in [1, 6]);
});

test('5 GHz in Europe: two share the channels without radar at 40 MHz; four are kept apart', () => {
	const two = run([radio(1, '5g', 36, 80, { '2': -60 }), radio(2, '5g', 36, 80, { '1': -60 })]);

	ok(apart(two[0]));
	eq(map(two[0], (x) => x.width), [40, 40]);
	eq(map(two[1], (v) => v.dfs), [null, null]);
	eq(map(run(two[0])[1], (v) => v.to), [null, null], 'stable once applied');

	const near = { '1': -60, '2': -60, '3': -60, '4': -60 };
	const four = run(map([1, 2, 3, 4], (n) => radio(n, '5g', 36, 80, near)));

	ok(apart(four[0]));
	ok(length(filter(four[1], (v) => v.dfs)) > 0, 'a radar channel is said');
	eq(length(filter(four[0], (x) => length(filter(W.channels_of('5g', x.channel, x.width), (c) => c >= 120 && c <= 128)))), 0, 'never weather radar');
	eq(map(run(four[0])[1], (v) => v.to), [null, null, null, null]);
});

test('5 GHz where 149 is allowed: both keep 80 MHz, one moves', () => {
	const us = { chans: map(US5, (c) => [c, 320]) };
	const r = run([radio(1, '5g', 36, 80, { '2': -60 }, us), radio(2, '5g', 36, 80, { '1': -60 }, us)]);

	ok(apart(r[0]));
	eq([map(r[0], (x) => x.width), length(filter(r[1], (v) => v.to))], [[80, 80], 1]);
});

test('only channels and widths the driver lists', () => {
	const few = { chans: [[36, 20], [40, 20], [44, 20], [48, 20]], widths: [20] };
	const r = run([radio(1, '5g', 36, 20, { '2': -50 }, few), radio(2, '5g', 36, 20, { '1': -50 }, few)]);

	ok(apart(r[0]));
	ok(!length(filter(r[0], (x) => x.width != 20 || !(x.channel in [36, 40, 44, 48]))));
	eq(run([radio(1, '5g', 36, 80, { '2': -50 }, { chans: [] }), radio(2, '5g', 100, 80, {})])[1][0].pinned, 'no-list');
	eq(run([radio(1, '2g', 1, 20, { '2': -60 }, { chans: [[1, 20]] }), radio(2, '2g', 1, 20, { '1': -60 }, { chans: [[1, 20]] })])[1][1].to, null, 'nowhere to go');
});

test('6 GHz: preferred scanning channels, apart', () => {
	const r = run([radio(1, '6g', 37, 160, { '2': -60 }), radio(2, '6g', 37, 160, { '1': -60 })]);

	ok(apart(r[0]));
	eq(length(filter(r[0], (x) => !W.is_psc(x.channel))), 0);
});

test('a mesh link and an uplink never move: the others do', () => {
	const r = run([radio(1, '5g', 36, 80, { '2': -40 }, { pinned: 'mesh' }), radio(2, '5g', 36, 80, { '1': -40 })]);

	eq([r[1][0].to, r[1][0].pinned], [null, 'mesh']);
	ok(r[1][1].to?.channel != null);
	ok(apart(r[0]));
});

test('neighbours count: the free channel of three is taken, own networks are no neighbours', () => {
	const busy = (ch, n) => map([1, 2, 3, 4], (i) => [mac(100 + n * 10 + i), ch, 20, 0, -50]);
	const a = radio(1, '2g', 1, 20), b = radio(2, '2g', 1, 20);

	a.nets = [...busy(6, 1), [mac(2), 1, 20, 0, -60]];
	b.nets = [...busy(6, 1), [mac(1), 1, 20, 0, -60]];

	const r = run([a, b]);

	eq(sort(map(r[0], (x) => x.channel), (x, y) => x - y), [1, 11]);
});

test('nothing to gain: nobody moves', () => {
	eq(map(run([radio(1, '2g', 1, 20, { '2': -70 }), radio(2, '2g', 6, 20, { '1': -70 })])[1], (v) => [v.to, v.with]), [[null, null], [null, null]]);
	eq(P.plan([]), []);
	eq(P.plan([{ name: 'x', radios: [] }]), [[]]);
});

test('on a radar channel without a scan: left alone, unless another one is on it', () => {
	const blind = { age: null };
	const alone = run([radio(1, '5g', 100, 80, {}, blind), radio(2, '5g', 36, 80, {})]);

	eq([alone[1][0].pinned, alone[1][0].to], ['no-scan', null]);

	const both = run([radio(1, '5g', 100, 80, {}, blind), radio(2, '5g', 100, 80, {}, blind)]);

	eq(both[1][0].pinned, null);
	ok(apart(both[0]));
});

test('power: lowered towards a neighbour that hears it too loud, from the list, not below the floor', () => {
	let r = run([radio(1, '2g', 1, 20, { '2': -48 }), radio(2, '2g', 6, 20, { '1': -70 })]);

	eq([r[1][0].to, r[1][1].to], [null, { power: 10 }], 'heard at -48: 10 dB at most');
	r = run([radio(1, '2g', 1, 20, { '2': -54 }), radio(2, '2g', 6, 20, {}, { powers: [5, 11, 17, 20] })]);
	eq(r[1][1].to, { power: 11 }, 'the nearest one listed below');
	r = run([radio(1, '5g', 36, 40, { '2': -30 }), radio(2, '5g', 44, 40, {})]);
	eq(r[1][1].to, { power: 14 });
	eq(run([radio(1, '5g', 36, 40, { '2': -30 }), radio(2, '5g', 44, 40, {}, { power: 15 })])[1][1].to, null, 'not worth it');
	eq(run([radio(1, '5g', 36, 40, { '2': -30 }), radio(2, '5g', 44, 40, {}, { powers: [] })])[1][1].to, null, 'no list, no power');
	eq(run([radio(1, '5g', 36, 40, { '2': -30 }), radio(2, '5g', 44, 40, {}, { pinned: 'mesh' })])[1][1].to, null, 'never on a link');
});

test('many access points: quick enough, all different where there is room', () => {
	const list = [], hears = {};

	for (let i = 1; i <= 33; i++)
		hears[i] = -65;

	for (let i = 1; i <= 33; i++)
		push(list, radio(i, '5g', 36, 80, hears));

	const t = clock(true);
	const p = P.plan(routers(list));
	const ms = (clock(true)[0] - t[0]) * 1000 + (clock(true)[1] - t[1]) / 1000000;

	eq(length(p), 33);
	ok(ms < 3000, `${ms} ms`);
});

/* ── orders ──────────────────────────────────────────────────────────── */

test('problem: what an order may hold', () => {
	const r = [radio(1, '5g', 100, 80), radio(2, '2g', 6, 20, {}, { pinned: 'uplink' })];

	eq(P.problem([{ radio: 'radio1', channel: 36, width: 80 }], r), null);
	eq(P.problem([{ radio: 'radio1', power: 14 }], r), null);

	for (let c in [
		[null, 'empty'], [[], 'empty'], [[{ radio: 'radio1' }], 'empty'], [[null], 'radio'], [[{ radio: 'radio9', power: 14 }], 'radio'],
		[[{ radio: 'radio1', power: 14 }, { radio: 'radio1', power: 14 }], 'radio'], [[{ radio: 'radio0', channel: 1, width: 20 }], 'pinned'],
		[[{ radio: 'radio1', channel: 149, width: 80 }], 'channel'], [[{ radio: 'radio1', channel: 132, width: 80 }], 'channel'],
		[[{ radio: 'radio1', channel: '36', width: 80 }], 'channel'], [[{ radio: 'radio1', width: 80 }], 'channel'],
		[[{ radio: 'radio1', channel: 36 }], 'width'], [[{ radio: 'radio1', channel: 36, width: 160 }], 'width'],
		[[{ radio: 'radio1', power: 21 }], 'power'], [[{ radio: 'radio1', power: 1 }], 'power'], [[{ radio: 'radio1', power: '14' }], 'power'],
	])
		eq(P.problem(c[0], r), c[1], sprintf('%J', c[0]));
});

test('order_ops: channel, width in the family of the radio, power; settled', () => {
	const cfg = { wireless: { radio1: { '.type': 'wifi-device', '.name': 'radio1', band: '5g', channel: 'auto', htmode: 'HE80' }, lan_5g: { '.type': 'wifi-iface', '.name': 'lan_5g' } } };
	const b = U.builder(cfg);

	P.order_ops(b, [{ radio: 'radio1', channel: 44, width: 40, power: 14 }, { radio: 'lan_5g', power: 14 }]);
	eq(b.ops(), [{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '44', htmode: 'HE40', txpower: '14' } }]);
	eq(P.order_of([{ radio: 'radio1', power: 14, evil: 1 }]), [{ radio: 'radio1', power: 14 }]);

	ok(P.settled([{ radio: 'radio1', channel: 44, width: 40 }], [radio(1, '5g', 44, 40)]));
	ok(!P.settled([{ radio: 'radio1', channel: 44, width: 40 }], [radio(1, '5g', 36, 40)]));
	ok(!P.settled([{ radio: 'radio1', power: 14 }], []), 'the radio must be back');
	ok(!P.settled([{ radio: 'radio1', power: 14 }], null));
});

test('state: asked, reported, ordered; only what was asked for is kept', () => {
	const s = P.state_of(null), own = { name: 'Home', radios: [radio(1, '5g', 36, 80, { '2': -60 })] };
	const peers = [{ id: 'a', name: 'Attic' }, { id: 'b', name: 'Barn', away: true }];

	eq(P.view(s, own, peers, 1000), { waiting: false, routers: [] });
	eq(P.heard_from(s, 'a', { report: { ask: 'x', radios: [] } }, 1000), false);
	P.ask(s, 'x', 1000);
	eq(P.to_send(s, 'a', 1010), { look: 'x' });

	let v = P.view(s, own, peers, 1010);

	eq([v.waiting, map(v.routers, (r) => [r.id, r.name, r.state])], [true, [[null, 'Home', 'ok'], ['a', 'Attic', 'waiting'], ['b', 'Barn', 'silent']]]);
	ok(P.heard_from(s, 'a', { report: { ask: 'x', radios: [radio(2, '5g', 36, 80, { '1': -60 })] } }, 1020));
	eq(P.to_send(s, 'a', 1030), {});
	v = P.view(s, own, peers, 1030);
	eq([v.waiting, v.looked], [false, 1000]);
	ok(v.routers[0].radios[0].to != null && v.routers[1].radios[0].to != null);
	ok(index(sprintf('%J', v), mac(1)) < 0, 'no address in what the screen gets');

	s.orders.a = { id: 'o1', at: 1030, radios: [{ radio: 'radio1', power: 14 }] };
	eq(P.to_send(s, 'a', 1040), { plan: { id: 'o1', radios: [{ radio: 'radio1', power: 14 }] } });
	eq(P.view(s, own, peers, 1040).routers[1].order, 'sent');
	eq(P.heard_from(s, 'a', { order: { id: 'o0', state: 'ok' } }, 1050), false);
	eq(P.heard_from(s, 'a', { order: { id: 'o1', state: 'root' } }, 1050), false);
	eq(P.to_send(s, 'a', 1030 + 3600), {}, 'an order does not wait for ever');
	ok(P.heard_from(s, 'a', { order: { id: 'o1', state: 'failed' } }, 1050));
	eq([P.to_send(s, 'a', 1060), P.view(s, own, peers, 1060).routers[1].order], [{}, 'failed']);
	eq(P.view(s, own, peers, 4600), { waiting: false, routers: [] }, 'an hour later');
	P.ask(s, 'y', 1100);
	eq([s.orders, s.reports], [{}, {}]);
});

done();
