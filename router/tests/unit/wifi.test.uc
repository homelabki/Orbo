// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the Wi-Fi scan and channel advisor (router/lib/orbo/wifi.uc) on fixtures.

'use strict';

import { test, eq, ok, done } from 't';
import * as W from 'orbo.wifi';
import * as FX from 'wifi_fixtures';

function row(advice, ch) {
	return filter(advice.channels, (r) => r.channel == ch)[0];
}

test('htmode widths', () => {
	eq(map(['HT20', 'HT40', 'HT40+', 'VHT80', 'HE160', 'EHT320', 'NOHT', null, 'bogus'], W.width_of),
		[20, 40, 40, 80, 160, 320, 20, 20, 20]);
});

test('channel blocks follow the standard alignment', () => {
	eq(W.channels_of('5g', 44, 80), [36, 40, 44, 48]);
	eq(W.channels_of('5g', 40, 40), [36, 40]);
	eq(W.channels_of('5g', 36, 160), [36, 40, 44, 48, 52, 56, 60, 64]);
	eq(W.channels_of('5g', 112, 80), [100, 104, 108, 112]);
	eq(W.channels_of('5g', 157, 80), [149, 153, 157, 161]);
	eq(W.channels_of('6g', 37, 160), [33, 37, 41, 45, 49, 53, 57, 61]);
	eq(W.channels_of('2g', 6, 20), [6]);
	eq(W.channels_of('2g', 1, 40), [1, 5]);
	eq(W.channels_of('2g', 11, 40), [7, 11]);
	eq(W.channels_of('2g', 6, 40, -1), [2, 6]);
	eq(W.span('2g', 6, 20), [2427, 2447]);
	eq(W.span('5g', 44, 80), [5170, 5250]);
});

test('2.4 GHz overlap: 1, 6 and 11 are clear of each other, 1 and 4 are not', () => {
	ok(!W.overlap(W.span('2g', 1, 20), W.span('2g', 6, 20)), '1/6');
	ok(!W.overlap(W.span('2g', 6, 20), W.span('2g', 11, 20)), '6/11');
	ok(W.overlap(W.span('2g', 1, 20), W.span('2g', 4, 20)), '1/4');
	ok(W.overlap(W.span('2g', 1, 40), W.span('2g', 6, 20)), '1 at 40 MHz / 6');
});

test('DFS guard: no scan when any channel of the span needs a radar check', () => {
	eq(W.scan_blocker('5g', 44, 80), null);
	eq(W.scan_blocker('5g', 36, 160), 'dfs', '36 at 160 MHz covers 52–64');
	eq(W.scan_blocker('5g', 52, 20), 'dfs');
	eq(W.scan_blocker('5g', 100, 80), 'dfs');
	eq(W.scan_blocker('5g', 144, 20), 'dfs');
	eq(W.scan_blocker('5g', 149, 80), null);
	eq(W.scan_blocker('2g', 6, 20), null);
	eq(W.scan_blocker('6g', 37, 160), null);
	ok(W.is_dfs('5g', 120) && W.is_weather('5g', 124) && !W.is_dfs('5g', 48) && !W.is_dfs('6g', 53));
});

test('normalize: keeps valid results, strongest first, adds width', () => {
	const r = W.normalize([
		{ bssid: 'aa:bb:cc:00:00:01', channel: 36, signal: -80, band: 5, ssid: '', mode: 'Master',
			vht_operation: { channel_width: 80, center_freq_1: 42, center_freq_2: 0 },
			ht_operation: { primary_channel: 36, secondary_channel_offset: 'above', channel_width: 2040 } },
		{ bssid: 'aa:bb:cc:00:00:02', channel: 40, signal: -50, ssid: 'Strong', quality: 60, quality_max: 70,
			ht_operation: { secondary_channel_offset: 'below' }, encryption: { enabled: false, extra: 1 } },
		{ bssid: 'aa:bb:cc:00:00:03', signal: -40 },
		'junk',
		{ bssid: 'aa:bb:cc:00:00:04', channel: 0, signal: -40 },
	], '5g');

	eq(r, [
		{ bssid: 'AA:BB:CC:00:00:02', mode: 'Master', channel: 40, signal: -50, band: 5, width: 40, ssid: 'Strong',
			quality: 60, quality_max: 70, sec: -1, encryption: { enabled: false } },
		{ bssid: 'AA:BB:CC:00:00:01', mode: 'Master', channel: 36, signal: -80, band: 5, width: 80, sec: 1 },
	]);
	eq(W.normalize(null, '2g'), []);
	eq(length(W.normalize(FX.scan('5g'), '5g')), 46);

	const many = [];

	for (let i = 0; i < 300; i++)
		push(many, { bssid: sprintf('02:00:00:00:%02x:%02x', i >> 8, i & 255), channel: 6, signal: -90 + i % 40 });

	eq(length(W.normalize(many, '2g')), W.MAX_RESULTS, 'capped');
});

test('cache: fresh for 5 minutes, force rescans only after 30 s', () => {
	const e = { at: 1000 };

	eq(W.decide(null, 1000, false), 'scan');
	eq(W.decide(e, 1000, false), 'cache');
	eq(W.decide(e, 1299, false), 'cache');
	eq(W.decide(e, 1300, false), 'scan', 'expired at 300 s');
	eq(W.decide(e, 1029, true), 'cache', 'force within 30 s');
	eq(W.decide(e, 1030, true), 'scan', 'force after 30 s');
	eq(W.decide(e, 900, false), 'scan', 'clock went back');
	eq(W.age(e, 1042), 42);
	ok(W.fresh(e, 1299) && !W.fresh(e, 1300));
});

test('regulatory channel list from freqlist, per band, with defaults', () => {
	eq(W.allowed_channels(FX.freqlist('5g'), '5g'), [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140]);
	eq(W.allowed_channels([...FX.freqlist('2g'), ...FX.freqlist('5g')], '2g'), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13], 'dual-band phy');
	eq(W.allowed_channels(FX.freqlist('2g'), '5g'), null);
	eq(W.allowed_channels(null, '5g'), null);
	eq(W.allowed_channels([{ channel: 1, mhz: 2412, flags: ['DISABLED'] }, { channel: 6, mhz: 2437 }], '2g'), [6]);
	eq(length(W.default_channels('2g', 'FR')), 13);
	eq(length(W.default_channels('2g', 'US')), 11);
	eq(W.default_channels('5g')[0], 36);
	eq(W.default_channels('5g', 'FR')[length(W.default_channels('5g', 'FR')) - 1], 140, 'no 144, no 149+ outside the wide plans');
	eq(W.default_channels('5g', 'US')[length(W.default_channels('5g', 'US')) - 1], 165);
	eq(W.default_channels('6g', 'FR')[length(W.default_channels('6g', 'FR')) - 1], 93);
});

test('signal weight', () => {
	eq(W.weight(-40), 1);
	eq(W.weight(-50), 1);
	eq(W.weight(-95), 0.1);
	eq(W.weight(null), 0.5);
	ok(W.weight(-60) > W.weight(-80));
});

test('design board, 5 GHz: channel 44 at 80 MHz is the least crowded, keep it', () => {
	const results = W.normalize(FX.scan('5g'), '5g');
	const a = W.score({ band: '5g', channel: 44, width: 80 }, results, W.allowed_channels(FX.freqlist('5g'), '5g'));

	eq(a.action, 'keep');
	eq(a.reason, 'least-crowded');
	eq(a.recommended, 44);
	eq(row(a, 44).networks, 1, 'only 1 other network uses it');
	eq(row(a, 36).networks, 5);
	eq(row(a, 44).current, true);
	eq(row(a, 44).recommended, true);
	eq(length(a.channels), 19, 'every FR channel, in order');
	eq(map(a.channels, (r) => r.channel)[8], 100);
	ok(row(a, 100).dfs && !row(a, 44).dfs);
	eq(row(a, 132).candidate, false, '132–144 at 80 MHz needs 144, not allowed in FR');
	ok(row(a, 120).load > row(a, 100).load, 'weather radar channels cost more');
	ok(row(a, 44).score > row(a, 36).score);
});

test('design board, 2.4 GHz: channel 6 is busy, switch to channel 1', () => {
	const results = W.normalize(FX.scan('2g'), '2g');
	const a = W.score({ band: '2g', channel: 6, width: 20 }, results, W.allowed_channels(FX.freqlist('2g'), '2g'));

	eq(a.action, 'switch');
	eq(a.reason, 'less-crowded');
	eq(a.recommended, 1);
	eq([row(a, 1).networks, row(a, 6).networks, row(a, 11).networks], [3, 7, 4]);
	eq(map(filter(a.channels, (r) => r.candidate), (r) => r.channel), [1, 6, 11]);
	ok(row(a, 3).overlapping == 3 + 7, 'channel 3 overlaps 1 and 6');
	ok(row(a, 3).load > row(a, 1).load + row(a, 6).load, 'adjacent overlap is worse than sharing');
});

test('hysteresis: a slightly better channel is not worth a move', () => {
	// One weak neighbour on our channel 1, nothing on 6: the gain (0.11) is under 0.75.
	const r = W.normalize([{ bssid: '02:00:00:00:00:01', channel: 1, signal: -90 }], '2g');
	const a = W.score({ band: '2g', channel: 1, width: 20 }, r, W.default_channels('2g', 'FR'));

	eq([a.action, a.reason, a.recommended], ['keep', 'within-margin', 1]);

	// A strong one: move.
	const r2 = W.normalize([{ bssid: '02:00:00:00:00:01', channel: 1, signal: -45 }], '2g');
	const a2 = W.score({ band: '2g', channel: 1, width: 20 }, r2, W.default_channels('2g', 'FR'));

	eq([a2.action, a2.recommended], ['switch', 6]);
});

test('a non-standard current channel is always moved to a candidate', () => {
	const a = W.score({ band: '2g', channel: 3, width: 20 }, [], W.default_channels('2g', 'FR'));

	eq([a.action, a.reason, a.recommended], ['switch', 'not-recommended', 1]);
});

test('empty air: ties prefer the current channel, then non-DFS, then the lowest', () => {
	const allowed = W.allowed_channels(FX.freqlist('5g'), '5g');

	eq(W.score({ band: '5g', channel: 36, width: 80 }, [], allowed).recommended, 36);
	eq(W.score({ band: '5g', channel: 48, width: 20 }, [], allowed).action, 'keep');

	const moved = W.score({ band: '5g', channel: 100, width: 80 }, [], allowed);

	eq([moved.action, moved.reason, moved.recommended], ['switch', 'less-crowded', 36], 'empty DFS loses to empty non-DFS');
	eq(row(moved, 100).load, 1.0);
	eq(row(moved, 36).load, 0.0);
	eq(row(moved, 36).score, 100);
});

test('own BSSIDs are not neighbours', () => {
	const r = W.normalize([{ bssid: '02:00:00:00:00:01', channel: 6, signal: -40 }], '2g');

	eq(row(W.score({ band: '2g', channel: 6, width: 20, own: ['02:00:00:00:00:01'] }, r, [1, 6, 11]), 6).networks, 0);
});

test('6 GHz: only preferred scanning channels are recommended', () => {
	const a = W.score({ band: '6g', channel: 37, width: 160 }, [], W.default_channels('6g'));

	ok(row(a, 37).candidate && !row(a, 33).candidate && row(a, 5).candidate);
});

test('5 GHz secondary overlap weighs less than a shared primary', () => {
	const allowed = W.allowed_channels(FX.freqlist('5g'), '5g');
	const same = W.normalize([{ bssid: '02:00:00:00:00:01', channel: 44, signal: -50 }], '5g');
	const sec = W.normalize([{ bssid: '02:00:00:00:00:01', channel: 36, signal: -50 }], '5g');
	const far = W.normalize([{ bssid: '02:00:00:00:00:01', channel: 36, signal: -50, ht_operation: { secondary_channel_offset: 'above' } }], '5g');

	eq(row(W.score({ band: '5g', channel: 44, width: 80 }, same, allowed), 44).load, 1.0);
	eq(row(W.score({ band: '5g', channel: 44, width: 80 }, sec, allowed), 44).load, 0.5);
	eq(row(W.score({ band: '5g', channel: 48, width: 40 }, far, allowed), 48).load, 0.0, '36+40 vs 44+48: no overlap');
	eq(row(W.score({ band: '5g', channel: 44, width: 80 }, far, allowed), 44).load, 0.5, '36+40 inside 36–48');
});

done();
