// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Scan fixtures in the shape rpcd's `iwinfo scan` returns (router/tests/unit/*wifi*.test.uc).
// The counts match the Wi-Fi design board and the UI mock (ui/src/mock/fixtures/scan.ts):
// 5 GHz channel 44 has 1 other network, 36 is busiest with 5; 2.4 GHz channel 6 has 7, 1 has 3, 11 has 4.

'use strict';

const COUNTS = {
	'2g': [[1, 3], [6, 7], [11, 4]],
	'5g': [[36, 5], [40, 3], [44, 1], [48, 2], [52, 2], [56, 3], [60, 2], [64, 2], [100, 2], [104, 3],
		[108, 2], [112, 2], [116, 4], [120, 2], [124, 2], [128, 3], [132, 2], [136, 2], [140, 2]],
};

const BAND = { '2g': 2, '5g': 5 };

function mhz(band, ch) {
	return band == '2g' ? 2407 + 5 * ch : 5000 + 5 * ch;
}

/**
 * One raw result per neighbour. Signals cycle through -60/-70/-80 dBm; 5 GHz neighbours are
 * 20 MHz (no ht secondary) so a channel's load is exactly its own neighbours.
 */
function scan(band, counts) {
	const out = [];
	let n = 0;

	for (let c in counts ?? COUNTS[band]) {
		for (let i = 0; i < c[1]; i++, n++) {
			push(out, {
				ssid: `Neighbour-${n}`,
				bssid: sprintf('02:00:00:%02x:%02x:%02x', BAND[band], c[0], i),
				mode: 'Master',
				band: BAND[band],
				channel: c[0],
				mhz: mhz(band, c[0]),
				signal: [-60, -70, -80][n % 3],
				quality: 40,
				quality_max: 70,
				ht_operation: { primary_channel: c[0], secondary_channel_offset: 'no secondary', channel_width: 20 },
				encryption: { enabled: true, wpa: [2], authentication: ['psk'], ciphers: ['ccmp'] },
			});
		}
	}

	return out;
}

/** rpcd `iwinfo freqlist` for an FR radio: 2.4 GHz 1–13 or 5 GHz 36–140 (no 144, no 149+). */
function freqlist(band) {
	const out = [];
	const chans = band == '2g' ? [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]
		: [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140];

	for (let c in chans)
		push(out, { channel: c, mhz: mhz(band, c), restricted: band == '5g' && c >= 52, active: false });

	return out;
}

export { COUNTS, scan, freqlist, mhz };
