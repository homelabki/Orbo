// Wi-Fi quality per device (#355) in the demo, like `orbo.wifi quality` (router/lib/orbo/wifiquality.uc): 24
// hours of five-minute points around each device's signal, a pure function of the clock. The Kids iPad went
// to 2.4 GHz and back two hours ago, or to the first access point that follows this router (#354).
import type { Client, WifiBand, WifiDevice, WifiDeviceHistory, WifiLink, WifiVerdict } from '../api/types';
import { noise } from './clock';

const SEED = 355;
export const STEP = 300;
const POINTS = 288;
const IPAD = '3C:22:FB:90:11:AE';

const median = (v: number[]) => [...v].sort((a, b) => a - b)[v.length >> 1]!;

export function verdict(signals: number[]): WifiVerdict {
  if (signals.length < 3) return null;
  const weak = (signals.filter((s) => s < -70).length * 100) / signals.length;
  if (weak >= 50) return 'weak';
  if (weak >= 20) return 'spotty';
  return median(signals) > -60 ? 'good' : 'fair';
}

export function history(c: Client, now: number, ap?: string): WifiDeviceHistory | null {
  if (!c.online || c.connection.type !== 'wifi' || c.connection.signal === undefined) return null;
  const k = c.connection;
  const link = { band: (k.band ?? '5g') as WifiBand, ssid: k.ssid ?? '' };
  const slot = now - (now % STEP);
  const away = c.mac === IPAD ? { from: slot - 27 * STEP, to: slot - 23 * STEP } : null;
  const other: WifiLink = ap ? { ...link, ap } : { ...link, band: '2g' };
  const points = Array.from({ length: POINTS }, (_, i) => {
    const t = slot - (POINTS - 1 - i) * STEP;
    const n = noise(c.mac, SEED, t / STEP);
    const there = away && t >= away.from && t < away.to;
    const signal = Math.round(k.signal! + (n - 0.5) * 6 - (there ? 12 : 0));
    const rate = Math.max(
      6,
      Math.round((link.band === '2g' || there ? 140 : 900) * (1 + (signal + 50) / 60)),
    );
    return {
      t,
      band: there ? other.band : link.band,
      ...(there && ap ? { ap } : {}),
      signal,
      rx: Math.round(rate * 0.8),
      tx: rate,
    };
  });
  const signals = points.map((p) => p.signal);
  const moves = away
    ? [
        { t: away.from + 60, from: link, to: other },
        { t: away.to + 120, from: other, to: link },
      ]
    : [];
  return {
    mac: c.mac,
    seen: now - (now % 60),
    link,
    signal: signals.at(-1)!,
    median: median(signals),
    moves: moves.length,
    verdict: verdict(signals),
    points,
    history: moves,
  };
}

const RANK = { weak: 0, far: 1, restless: 2, spotty: 3, fair: 4, good: 5 };

export function list(clients: Client[], now: number): WifiDevice[] {
  return clients
    .flatMap((c): WifiDevice[] => {
      const h = history(c, now);
      if (!h) return [];
      const { points: _p, history: _h, ...d } = h;
      return [d];
    })
    .sort(
      (a, b) =>
        (a.verdict ? RANK[a.verdict] : 6) - (b.verdict ? RANK[b.verdict] : 6) ||
        a.median - b.median ||
        (a.mac < b.mac ? -1 : 1),
    );
}
