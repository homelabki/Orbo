// DNS statistics (#294): what the screen shows from `orbo.dns stats`. Pure, unit-tested.
import type { DnsBucket, DnsCount, DnsInsights } from '$api';
import { t } from '$i18n';
import { clock, num } from './model';

export interface Tile {
  label: string;
  value: string;
  sub: string;
}

const pct = (a: number, b: number) => (b > 0 ? ((a / b) * 100).toFixed(1) : '0');

/** The four counters: lookups, blocked share, answered from cache, devices that asked. */
export function counters(s: DnsInsights): Tile[] {
  const week = s.range === '7d';
  return [
    {
      label: t('dns.ins.lookups'),
      value: num(s.lookups),
      sub: t(week ? 'dns.ins.period7d' : 'dns.ins.period24h'),
    },
    {
      label: t('dns.ins.blocked'),
      value: num(s.blocked),
      sub: t('dns.ins.share', { pct: pct(s.blocked, s.lookups) }),
    },
    {
      label: t('dns.ins.cached'),
      value: `${Math.round(s.lookups ? (s.cached / s.lookups) * 100 : 0)}%`,
      sub: t('dns.ins.cachedSub', { count: num(s.cached) }),
    },
    {
      label: t('dns.ins.devices'),
      value: num(s.devices),
      sub: t(week ? 'dns.ins.devices7d' : 'dns.ins.devicesToday'),
    },
  ];
}

export interface Bar {
  t: number;
  /** Heights in % of the tallest bucket. */
  allowed: number;
  blocked: number;
  label: string;
  tip: string;
}

/** Stacked bars (allowed below, blocked on top) scaled to the busiest bucket. */
export function bars(buckets: DnsBucket[], daily: boolean): Bar[] {
  const top = Math.max(1, ...buckets.map((b) => b.allowed + b.blocked));
  return buckets.map((b) => {
    const label = daily ? new Date(b.t * 1000).toLocaleDateString([], { weekday: 'short' }) : clock(b.t);
    return {
      t: b.t,
      allowed: (b.allowed / top) * 100,
      blocked: b.blocked ? Math.max(1.5, (b.blocked / top) * 100) : 0,
      label,
      tip: t('dns.ins.tip', { when: label, count: num(b.allowed + b.blocked), blocked: num(b.blocked) }),
    };
  });
}

/** The chart's text alternative: total and the busiest bucket. */
export function chartLabel(buckets: DnsBucket[], daily: boolean): string {
  const total = buckets.reduce((n, b) => n + b.allowed + b.blocked, 0);
  if (!total) return t('dns.ins.chartEmpty');
  const peak = buckets.reduce((a, b) => (b.allowed + b.blocked > a.allowed + a.blocked ? b : a));
  const when = daily ? new Date(peak.t * 1000).toLocaleDateString([], { weekday: 'long' }) : clock(peak.t);
  return t('dns.ins.chartLabel', { count: num(total), when, peak: num(peak.allowed + peak.blocked) });
}

export interface Row {
  key: string;
  name: string;
  count: number;
  /** Bar width, % of the first row. */
  width: number;
}

/** A top-10 list with bar widths relative to its first row. */
export function rows<T extends DnsCount>(
  xs: T[],
  name: (x: T) => string = (x) => x.domain,
): (Row & { item: T })[] {
  const first = Math.max(1, xs[0]?.count ?? 1);
  return xs.map((x) => ({
    key: x.domain,
    name: name(x),
    count: x.count,
    width: (x.count / first) * 100,
    item: x,
  }));
}
