import { describe, expect, it } from 'vitest';
import type { DnsInsights } from '$api';
import { bars, chartLabel, counters, rows } from './insights';

const ins = (o: Partial<DnsInsights> = {}): DnsInsights => ({
  enabled: true,
  range: '24h',
  buckets: [
    { t: 1795000000, allowed: 90, blocked: 10 },
    { t: 1795003600, allowed: 0, blocked: 0 },
    { t: 1795007200, allowed: 150, blocked: 50 },
  ],
  lookups: 300,
  blocked: 60,
  cached: 123,
  devices: 7,
  top_domains: [],
  top_blocked: [],
  top_clients: [],
  ...o,
});

describe('DNS statistics (#294)', () => {
  it('counters: lookups, blocked share, cache share, devices', () => {
    expect(counters(ins()).map((c) => [c.label, c.value, c.sub])).toEqual([
      ['Lookups', '300', 'in the last 24 hours'],
      ['Blocked', '60', '20.0% of lookups'],
      ['Answered from cache', '41%', '123 lookups, no trip to the internet'],
      ['Devices that asked', '7', 'today'],
    ]);
    expect(counters(ins({ range: '7d', lookups: 0, blocked: 0, cached: 0 }))[2]!.value).toBe('0%');
  });

  it('bars scale to the busiest bucket; empty ones have no height', () => {
    const b = bars(ins().buckets, false);
    expect(b.map((x) => [x.allowed, x.blocked])).toEqual([
      [45, 5],
      [0, 0],
      [75, 25],
    ]);
    expect(b[0]!.tip).toMatch(/100 lookups · 10 blocked$/);
    expect(chartLabel(ins().buckets, false)).toMatch(/^300 lookups, busiest at .* with 200$/);
    expect(chartLabel([], true)).toBe('No lookups yet');
  });

  it('list rows: widths relative to the first', () => {
    expect(
      rows([
        { domain: 'a.example', count: 40 },
        { domain: 'b.example', count: 10 },
      ]).map((r) => [r.name, r.width]),
    ).toEqual([
      ['a.example', 100],
      ['b.example', 25],
    ]);
  });
});
