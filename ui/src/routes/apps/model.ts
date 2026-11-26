// Apps screen (#78): pure helpers over `orbo.apps status`. rx = what the device downloaded, tx =
// what it uploaded; shares are of the busiest app (bars) or of the app's total (devices).
import type { AppDay, AppsStatus, AppUsage, Client } from '$api';
import { t } from '$i18n';
import { bytes } from '../traffic/model';

export { bytes };

export const total = (a: { rx: number; tx: number }) => a.rx + a.tx;

/** Percent of `part` in `whole`, 0 when there is nothing. */
export const pct = (part: number, whole: number) => (whole > 0 ? (part / whole) * 100 : 0);

export interface AppRow {
  id: string;
  name: string;
  rx: number;
  tx: number;
  /** Bar widths, percent of the busiest app. */
  rxBar: number;
  txBar: number;
}

/** Today's apps with bars scaled to the busiest one. */
export function appRows(apps: { id: string; name: string; rx: number; tx: number }[]): AppRow[] {
  const top = Math.max(0, ...apps.map(total));
  return apps.map((a) => ({
    id: a.id,
    name: a.name,
    rx: a.rx,
    tx: a.tx,
    rxBar: pct(a.rx, top),
    txBar: pct(a.tx, top),
  }));
}

/** Per-app totals over the days (busiest first), at most `limit`. */
export function weekTotals(
  days: AppDay[],
  limit = 10,
): { id: string; name: string; rx: number; tx: number }[] {
  const by = new Map<string, { id: string; name: string; rx: number; tx: number }>();
  for (const d of days)
    for (const a of d.apps) {
      const e = by.get(a.id) ?? { id: a.id, name: a.name, rx: 0, tx: 0 };
      e.rx += a.rx;
      e.tx += a.tx;
      by.set(a.id, e);
    }
  return [...by.values()].sort((a, b) => total(b) - total(a) || a.id.localeCompare(b.id)).slice(0, limit);
}

/** Total bytes of each day (oldest first). */
export const dayTotals = (days: AppDay[]) => days.map((d) => d.apps.reduce((s, a) => s + total(a), 0));

export interface DeviceRow {
  mac: string;
  name: string;
  rx: number;
  tx: number;
  /** Percent of the app's total. */
  share: number;
}

/** An app's devices, named from the client list (the MAC when unknown). */
export function deviceRows(app: AppUsage, clients: Client[] | undefined): DeviceRow[] {
  const sum = total(app);
  return app.devices.map((d) => ({
    mac: d.mac,
    name: clients?.find((c) => c.mac.toUpperCase() === d.mac.toUpperCase())?.name ?? d.mac,
    rx: d.rx,
    tx: d.tx,
    share: pct(total(d), sum),
  }));
}

/** The screen's heading. */
export function headline(s: AppsStatus): string {
  const top = s.apps.find((a) => a.id !== 'unknown' && a.id !== 'other');
  if (!top) return t('apps.headline.none');
  return t('apps.headline', { app: top.name, value: bytes(total(top)) });
}

/** "Mon 23" for a `YYYY-MM-DD` day. */
export function dayLabel(day: string): string {
  const [y, m, d] = day.split('-').map(Number);
  return new Date(y!, m! - 1, d!).toLocaleDateString([], {
    weekday: 'short',
    day: 'numeric',
    month: 'short',
  });
}
