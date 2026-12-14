// Wi-Fi quality of a device (#355): the points of the last 24 hours laid out for the chart.
import type { WifiDeviceHistory, WifiLink, WifiVerdict } from '$api';
import { t } from '$i18n';
import { clockTime } from '$lib/apply/format';
import { bandLabel } from './model';

export const VERDICT_TONE = {
  good: 'success',
  fair: 'info',
  spotty: 'warning',
  restless: 'warning',
  far: 'warning',
  weak: 'danger',
} as const satisfies Record<NonNullable<WifiVerdict>, string>;

/**
 * A link in words: the band; the access point once one that follows this router is involved (`named`); the
 * network name when it changes.
 */
export const linkLabel = (l: WifiLink, named: boolean, ssid = false) =>
  [named && (l.ap ?? t('clients.wifi.thisRouter')), ssid && l.ssid, bandLabel(l.band)]
    .filter(Boolean)
    .join(', ');

type Point = WifiDeviceHistory['points'][number];

/**
 * One value per step over 24 hours, NaN (a gap) while the device was not there. Signals are shifted by 100:
 * -100 dBm is the bottom of the chart.
 */
export function wifiSeries(points: Point[], now: number, step: number) {
  const n = Math.round(86_400 / step);
  const first = now - (now % step) - (n - 1) * step;
  const at: (Point | undefined)[] = Array.from({ length: n });
  for (const p of points) {
    const i = Math.round((p.t - first) / step);
    if (i >= 0 && i < n) at[i] = p;
  }
  const values = (f: (p: Point) => number) => at.map((p) => (p ? f(p) : NaN));
  return {
    at,
    signal: values((p) => Math.max(0, p.signal + 100)),
    rx: values((p) => p.rx),
    tx: values((p) => p.tx),
    labels: [0, 0.25, 0.5, 0.75, 1].map((x) => clockTime(first + Math.round(x * (n - 1)) * step)),
  };
}
