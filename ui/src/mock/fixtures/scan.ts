// Neighbouring networks for `iwinfo scan` (Wi-Fi board channel chart). Counts are other networks
// per channel; channel 44 has 1 ("Only 1 other network uses it"), 2.4 GHz channel 6 has 7, channel 1 has 3.
import type { ScanResult } from '../../api/types';
import { hash } from '../clock';

const CHANNELS: Record<'2g' | '5g' | '6g', [channel: number, count: number][]> = {
  '2g': [
    [1, 3],
    [6, 7],
    [11, 4],
  ],
  // prettier-ignore
  '5g': [[36, 5], [40, 3], [44, 1], [48, 2], [52, 2], [56, 3], [60, 2], [64, 2], [100, 2], [104, 3], [108, 2], [112, 2], [116, 4], [120, 2], [124, 2], [128, 3], [132, 2], [136, 2], [140, 2]],
  '6g': [
    [5, 1],
    [69, 1],
  ],
};

const NAMES = [
  'Neighbour-5G',
  'Livebox-7A2C',
  'Freebox-3E91D4',
  'SFR_B8F0',
  'Bbox-41C2F7',
  'Dupont family',
  'TP-Link_9C4E',
  'Pretty Fly for a WiFi',
  'Apt-3B',
  'FRITZ!Box 7590 KQ',
  'Martin-Wifi',
  'HP-Print-5A-LaserJet',
  'iPhone de Léa',
  'Bistro-Clients',
  'Vodafone-2C41',
  'eero',
];

const BAND_GHZ = { '2g': 2, '5g': 5, '6g': 6 } as const;

export function scanFixture(band: '2g' | '5g' | '6g'): ScanResult[] {
  const out: ScanResult[] = [];
  let n = 0;
  for (const [channel, count] of CHANNELS[band]) {
    for (let i = 0; i < count; i++, n++) {
      const h = hash(`${band}:${channel}:${i}`);
      // 5 GHz neighbours are heard weaker (walls), the one on channel 44 weakest (far away).
      const signal = band === '5g' ? (channel === 44 ? -86 : -64 - (h % 20)) : -48 - (h % 42);
      const open = h % 17 === 0;
      const wpa3 = band === '6g' || h % 3 === 0;
      out.push({
        ssid: h % 11 === 0 ? undefined : NAMES[(n + (BAND_GHZ[band] - 2) * 5) % NAMES.length],
        bssid: [0x02, (h >>> 24) & 0xff, (h >>> 16) & 0xff, (h >>> 8) & 0xff, h & 0xff, (n * 7) & 0xff]
          .map((b) => b.toString(16).padStart(2, '0').toUpperCase())
          .join(':'),
        mode: 'Master',
        channel,
        signal,
        quality: Math.max(0, Math.min(70, signal + 110)),
        quality_max: 70,
        band: BAND_GHZ[band],
        encryption: open
          ? { enabled: false }
          : {
              enabled: true,
              wpa: wpa3 ? [3] : [2],
              authentication: wpa3 ? ['sae'] : ['psk'],
              ciphers: ['ccmp'],
            },
      });
    }
  }
  return out;
}
