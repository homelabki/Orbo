// wifi scan (#45): `orbo.wifi scan` / `advise` for the mock, following router/ucode/orbo-wifi.uc and
// the scoring of router/lib/orbo/wifi.uc (same factors, penalties and hysteresis; keep them in sync).
// Neighbours come from fixtures/scan.ts, so the demo shows the Wi-Fi board: 5 GHz keeps channel 44,
// 2.4 GHz is told to move from 6 to 1. Scan times are kept per radio for the 5-minute cache.
import type {
  ScanResult,
  WifiAdvice,
  WifiAdviceReason,
  WifiChannelScore,
  WifiRadioScan,
  WirelessStatus,
} from '../api/types';
import type { Band } from './fixtures';

export const CACHE_TTL = 300;
export const FORCE_MIN = 30;
const HYSTERESIS = 0.75;
const DFS_PENALTY = 1;
const WEATHER_PENALTY = 1.5;
const SECONDARY_FACTOR = 0.5;
const ADJACENT_FACTOR = 1.2;

export const widthOf = (htmode: unknown): number => {
  const m = /^(HT|VHT|HE|EHT)(20|40|80|160|320)[+-]?$/.exec(typeof htmode === 'string' ? htmode : '');
  return m ? Number(m[2]) : 20;
};

const freq = (band: Band, ch: number) =>
  band === '2g' ? (ch === 14 ? 2484 : 2407 + 5 * ch) : band === '6g' ? 5950 + 5 * ch : 5000 + 5 * ch;
export const isDfs = (band: Band, ch: number) => band === '5g' && ch >= 52 && ch <= 144;
const isWeather = (band: Band, ch: number) => band === '5g' && ch >= 120 && ch <= 128;
const isPsc = (ch: number) => ch >= 5 && ch <= 229 && (ch - 5) % 16 === 0;

export function channelsOf(band: Band, ch: number, width: number, sec?: number): number[] {
  const n = Math.max(1, Math.floor(Math.min(width, 320) / 20));
  if (band === '2g') {
    if (n === 1) return [ch];
    const s = sec ?? (ch <= 7 ? 1 : -1);
    return s > 0 ? [ch, ch + 4] : [ch - 4, ch];
  }
  const base = band === '6g' ? 1 : ch >= 149 ? 149 : 36;
  const start = base + Math.floor((ch - base) / (4 * n)) * 4 * n;
  return Array.from({ length: n }, (_, i) => start + 4 * i);
}

function span(band: Band, ch: number, width: number, sec?: number): [number, number] {
  const c = channelsOf(band, ch, width, sec);
  return [freq(band, c[0]!) - 10, freq(band, c[c.length - 1]!) + 10];
}
const overlap = (a: [number, number], b: [number, number]) => a[0] < b[1] && b[0] < a[1];
const weight = (signal: number) => Math.max(0.1, Math.min(1, (signal + 95) / 45));
const round2 = (x: number) => Math.round(x * 100) / 100;
const range = (from: number, to: number, step: number) =>
  Array.from({ length: Math.floor((to - from) / step) + 1 }, (_, i) => from + i * step);

/** The demo router is in France: what `iwinfo freqlist` would allow. */
export const ALLOWED: Record<Band, number[]> = {
  '2g': range(1, 13, 1),
  '5g': [...range(36, 64, 4), ...range(100, 140, 4)],
  '6g': range(1, 93, 4),
};

export function score(
  radio: { band: Band; channel: number; width: number },
  results: ScanResult[],
  allowed: number[],
): Pick<WifiAdvice, 'action' | 'reason' | 'recommended' | 'channels'> {
  const { band, width, channel: cur } = radio;
  const nb = results.map((r) => ({ r, s: span(band, r.channel, r.width ?? 20, r.sec) }));
  const chans = [...new Set([...allowed, cur])].sort((a, b) => a - b);
  const candidate = (ch: number) =>
    allowed.includes(ch) &&
    (band === '2g'
      ? ch === 1 || ch === 6 || ch === 11
      : (band !== '6g' || isPsc(ch)) && channelsOf(band, ch, width).every((c) => allowed.includes(c)));

  const rows: WifiChannelScore[] = chans.map((ch) => {
    const mine = span(band, ch, width);
    let load = 0;
    let overlapping = 0;
    for (const { r, s } of nb) {
      if (!overlap(mine, s)) continue;
      overlapping++;
      load += weight(r.signal) * (r.channel === ch ? 1 : band === '2g' ? ADJACENT_FACTOR : SECONDARY_FACTOR);
    }
    const block = channelsOf(band, ch, width);
    const dfs = block.some((c) => isDfs(band, c));
    if (dfs) load += DFS_PENALTY;
    if (block.some((c) => isWeather(band, c))) load += WEATHER_PENALTY;
    return {
      channel: ch,
      networks: nb.filter(({ r }) => r.channel === ch).length,
      overlapping,
      load: round2(load),
      score: Math.round(100 / (1 + load)),
      dfs,
      candidate: candidate(ch),
      ...(ch === cur ? { current: true as const } : {}),
    };
  });

  const cands = rows.filter((r) => r.candidate);
  const current = rows.find((r) => r.current);
  if (!cands.length) return { action: 'keep', reason: 'no-candidate', recommended: cur, channels: rows };
  const best = [...cands].sort(
    (a, b) =>
      a.load - b.load ||
      Number(!!b.current) - Number(!!a.current) ||
      Number(a.dfs) - Number(b.dfs) ||
      a.channel - b.channel,
  )[0]!;
  let action: 'keep' | 'switch' = 'switch';
  let reason: WifiAdviceReason = 'less-crowded';
  let pick = best;
  if (current?.candidate) {
    if (best.channel === current.channel) {
      action = 'keep';
      reason = 'least-crowded';
    } else if (current.load - best.load < HYSTERESIS) {
      action = 'keep';
      reason = 'within-margin';
      pick = current;
    }
  } else if (current) reason = 'not-recommended';
  pick.recommended = true;
  return { action, reason, recommended: pick.channel, channels: rows };
}

export interface MockRadio {
  name: string;
  band: Band;
  up: boolean;
  ifname?: string;
  channel: number;
  width: number;
  country?: string;
}

/** Radios as orbo-wifi.uc sees them: netifd status plus the operating channel. */
export function radios(status: WirelessStatus, channelOf: (ifname: string) => number | null): MockRadio[] {
  return Object.entries(status)
    .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
    .map(([name, r]) => {
      const band = (r.config.band ?? '5g') as Band;
      const ifname =
        r.interfaces.find((i) => i.ifname && i.config.mode === 'ap')?.ifname ??
        r.interfaces.find((i) => i.ifname)?.ifname;
      const configured = Number(r.config.channel);
      return {
        name,
        band,
        up: r.up && !r.disabled,
        ifname,
        channel: (ifname && channelOf(ifname)) || configured,
        width: widthOf(r.config.htmode),
        country: typeof r.config.country === 'string' ? r.config.country : undefined,
      };
    });
}

/**
 * One radio's scan view. `scans` holds the last scan time per radio (ms) and is updated in place
 * when a scan runs; `now` is ms.
 */
export function scanRadio(
  r: MockRadio,
  scans: Record<string, number>,
  now: number,
  force: boolean,
  results: (band: Band) => ScanResult[],
): WifiRadioScan {
  const view = (at: number | undefined, cached: boolean, skipped?: WifiRadioScan['skipped']) => {
    const v: WifiRadioScan = { radio: r.name, band: r.band, cached, results: [] };
    if (r.up && r.ifname) {
      v.channel = r.channel;
      v.width = r.width;
      if (r.country) v.country = r.country;
    }
    if (skipped) v.skipped = skipped;
    if (at !== undefined) {
      const age = Math.max(0, Math.floor((now - at) / 1000));
      v.scanned_at = Math.floor(at / 1000);
      v.age = age;
      v.stale = age >= CACHE_TTL;
      v.results = results(r.band);
    }
    return v;
  };
  const at = scans[r.name];
  if (!r.up) return view(at, at !== undefined, 'down');
  if (!r.ifname) return view(at, at !== undefined, 'no-interface');
  if (r.band === '5g' && channelsOf('5g', r.channel, r.width).some((c) => isDfs('5g', c)))
    return view(at, at !== undefined, 'dfs');
  const age = at === undefined || now < at ? null : (now - at) / 1000;
  if (age !== null && age < CACHE_TTL && !(force && age >= FORCE_MIN)) return view(at, true);
  scans[r.name] = now;
  return view(now, false);
}

export function advise(r: MockRadio, v: WifiRadioScan): WifiAdvice {
  const { results, ...rest } = v;
  const out: WifiAdvice = { ...rest, networks: results.length, channels: [] };
  if (v.scanned_at === undefined || v.channel === undefined) return out;
  return { ...out, ...score({ band: r.band, channel: r.channel, width: r.width }, results, ALLOWED[r.band]) };
}
