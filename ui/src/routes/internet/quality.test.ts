// Connection quality over time (#254): lines (one Internet unless dual WAN, #217), outages,
// failovers, the summary and chart buckets; and the demo's 24 hours.
import { describe, expect, it } from 'vitest';
import type { ConnectionQuality, QualityLive, QualitySample, WanOverview } from '$api';
import { live as mockLive, quality as mockQuality } from '../../mock/quality';
import { at, buckets, failovers, lines, outages, stats, within } from './quality';
import { liveAdd, liveQuality, period, RANGES, series } from './quality'; // live view (#308)

const T = 1795350000 - (1795350000 % 60);
const up = (i: number, ms = 10, extra: Partial<QualitySample> = {}): QualitySample => ({
  t: T + i * 60,
  state: 'up',
  ms,
  jitter: 1,
  loss: 0,
  ...extra,
});
const down = (i: number): QualitySample => ({ t: T + i * 60, state: 'down' });

const single: WanOverview = {
  uplinks: [
    { interface: 'wan', proto: 'dhcp', up: false, dns: [] },
    { interface: 'wwan', proto: 'dhcp', up: true, dns: [] },
  ],
  modems: [],
};
const dual: WanOverview = {
  policy: 'failover',
  uplinks: [
    { interface: 'wan', name: 'Fiber', proto: 'dhcp', up: true, dns: [], mwan3: 'online' },
    { interface: 'wan2', name: 'Cable', proto: 'dhcp', up: true, dns: [], mwan3: 'standby' },
  ],
  modems: [],
};
const q = (uplinks: ConnectionQuality['uplinks']): ConnectionQuality => ({
  enabled: true,
  interval: 60,
  count: 5,
  uplinks,
});

describe('lines (#217)', () => {
  it('outside dual WAN merges the uplinks into one Internet line', () => {
    const data = q([
      { interface: 'wwan', targets: [], samples: [up(2, 30), up(3, 30)] },
      { interface: 'wan', targets: [], samples: [up(0), up(1), down(2)] },
    ]);
    const l = lines(data, single);
    expect(l.map((x) => x.id)).toEqual(['internet']);
    expect(l[0]!.samples.map((s) => [s.t - T, s.ms])).toEqual([
      [0, 10],
      [60, 10],
      [120, 30],
      [180, 30],
    ]);
  });
  it('dual WAN keeps one line per uplink, in wan, wan2, wwan order', () => {
    const data = q([
      { interface: 'wan2', targets: [], samples: [up(0)] },
      { interface: 'wan', targets: [], samples: [up(0)] },
    ]);
    expect(lines(data, dual).map((x) => x.id)).toEqual(['wan', 'wan2']);
  });
  it('nothing measured: no line', () => {
    expect(lines(q([]), single)).toEqual([]);
  });
});

describe('outages and failovers', () => {
  it('a run of minutes down or with every ping lost is one outage', () => {
    const o = outages({
      id: 'internet',
      samples: [up(0), down(1), up(2, 10, { loss: 100, ms: undefined }), up(3), down(5)],
    });
    expect(o).toEqual([
      { line: 'internet', from: T + 60, to: T + 180, ongoing: false },
      { line: 'internet', from: T + 300, to: T + 360, ongoing: true },
    ]);
  });
  it('a short gap without samples does not split an outage, a long one does', () => {
    expect(outages({ id: 'wan', samples: [down(0), down(2)] })).toHaveLength(1);
    expect(outages({ id: 'wan', samples: [down(0), down(5)] })).toHaveLength(2);
  });
  it('failover: the uplink carrying the traffic changes, and back', () => {
    const data = q([
      { interface: 'wan', targets: [], samples: [up(0), down(1), down(2), up(3)] },
      {
        interface: 'wan2',
        targets: [],
        samples: [up(0, 20, { state: 'standby' }), up(1, 20), up(2, 20), up(3, 20, { state: 'standby' })],
      },
    ]);
    expect(failovers(data)).toEqual([
      { t: T + 60, from: 'wan', to: 'wan2' },
      { t: T + 180, from: 'wan2', to: 'wan' },
    ]);
  });
});

describe('stats and buckets', () => {
  it('median latency, mean jitter and loss, outage minutes', () => {
    const s = stats([up(0, 8), up(1, 12, { jitter: 3, loss: 20 }), up(2, 30), down(3)]);
    expect(s).toEqual({
      ms: 12,
      jitter: 1.7,
      loss: 6.7,
      outages: 1,
      outageMinutes: 1,
      outageSeconds: 60,
      minutes: 4,
    });
  });
  it('nothing measured: no figures', () => {
    expect(stats([down(0)])).toEqual({ outages: 1, outageMinutes: 1, outageSeconds: 60, minutes: 1 });
  });
  it('buckets average their minutes; a gap is NaN; down counts as 100 % lost', () => {
    const b = buckets([up(0, 10), up(1, 20), down(2)], T, T + 240, 4);
    expect(b.ms.slice(0, 2)).toEqual([10, 20]);
    expect(Number.isNaN(b.ms[2])).toBe(true);
    expect(b.loss.slice(0, 3)).toEqual([0, 0, 100]);
    expect(Number.isNaN(b.loss[3])).toBe(true);
  });
  it('within and at', () => {
    expect(within([up(0), up(1), up(2)], T + 60, T + 120).map((s) => s.t)).toEqual([T + 60]);
    expect([at(T - 10, T, T + 100), at(T + 50, T, T + 100), at(T + 200, T, T + 100)]).toEqual([0, 0.5, 1]);
  });
});

describe('demo data', () => {
  const start = Date.UTC(2026, 10, 22, 13, 2, 0);
  it('24 hours of Fiber and Cable with the Logs board outage and its failover', () => {
    const data = mockQuality(dual, start, start + 30_000);
    expect(data.uplinks.map((u) => [u.interface, u.samples.length])).toEqual([
      ['wan', 1440],
      ['wan2', 1440],
    ]);
    const [fiber] = lines(data, dual);
    const o = outages(fiber!);
    expect(o).toHaveLength(1);
    expect((o[0]!.to - o[0]!.from) / 60).toBe(4);
    expect(failovers(data)).toHaveLength(2);
    const s = stats(fiber!.samples);
    expect(s.ms).toBeGreaterThan(7);
    expect(s.ms).toBeLessThan(15);
    expect(s.loss).toBeLessThan(2);
    expect(mockQuality(dual, start, start + 30_000)).toEqual(data);
  });
  it('outside dual WAN only the uplink in use', () => {
    const data = mockQuality(single, start, start);
    expect(data.uplinks.map((u) => u.interface)).toEqual(['wwan']);
  });
});

// shorter periods and the live view (#308)
describe('periods and the live view (#308)', () => {
  it('minute periods draw one point per sample; 24 h five-minute points; live one per round', () => {
    expect(RANGES).toEqual(['live', '5m', '15m', '1h', '24h']);
    expect(period('5m')).toEqual({ seconds: 300, step: 60, points: 5 });
    expect(period('15m')).toEqual({ seconds: 900, step: 60, points: 15 });
    expect(period('24h').points).toBe(288);
    expect(period('live')).toEqual({ seconds: 60, step: 2, points: 30 });
    const b = buckets([up(0, 10), up(1, 20), up(4, 40)], T, T + 300, period('5m').points);
    expect(b.ms).toEqual([10, 20, NaN, NaN, 40]);
  });

  const round = (dt: number, ms?: number, loss = 0, state: 'up' | 'down' = 'up'): QualityLive => ({
    enabled: true,
    interval: 2,
    t: T + dt,
    uplinks: [
      {
        interface: 'wan',
        state,
        targets: state === 'down' ? [] : ['1.1.1.1'],
        ...(ms === undefined ? {} : { ms }),
        ...(state === 'down' ? {} : { loss }),
      },
    ],
  });

  it('liveAdd keeps one copy of a round, drops old ones and rounds without a time', () => {
    let r: QualityLive[] = [];
    r = liveAdd(r, { enabled: true, interval: 2, uplinks: [] });
    expect(r).toEqual([]);
    r = liveAdd(r, round(0, 10));
    r = liveAdd(r, round(0, 10));
    r = liveAdd(r, round(2, 12));
    expect(r.map((x) => x.t)).toEqual([T, T + 2]);
    r = liveAdd(r, round(61, 9));
    expect(r.map((x) => x.t)).toEqual([T + 2, T + 61]);
  });

  it('liveQuality: one sample per round, jitter from the previous round, outages in seconds', () => {
    const rounds = [
      round(0, 10),
      round(2, 14),
      round(4, undefined, 100),
      round(6, undefined, 100),
      round(8, 12),
    ];
    const q = liveQuality(rounds);
    expect(q.updated).toBe(T + 8);
    const [line] = lines(q);
    expect(line!.samples.map((s) => s.jitter)).toEqual([undefined, 4, undefined, undefined, undefined]);
    const s = stats(line!.samples, line!.id, 2);
    expect(s).toMatchObject({ ms: 12, outages: 1, outageSeconds: 4, outageMinutes: 0 });
    const p = series(line!.samples, 6);
    expect(p.ms).toEqual([NaN, 10, 14, NaN, NaN, 12]);
    expect(p.loss).toEqual([NaN, 0, 0, 100, 100, 0]);
  });

  it('a down uplink counts as lost in the live chart', () => {
    const [line] = lines(liveQuality([round(0, undefined, 0, 'down')]));
    expect(series(line!.samples, 1).loss).toEqual([100]);
  });

  it('the demo: a round every 2 s, the same numbers for the same time, both uplinks with dual WAN', () => {
    const now = T * 1000 + 1500;
    const a = mockLive(dual, now);
    expect(a.t).toBe(T);
    expect(a.interval).toBe(2);
    expect(a.uplinks.map((u) => [u.interface, u.state])).toEqual([
      ['wan', 'up'],
      ['wan2', 'standby'],
    ]);
    expect(mockLive(dual, now + 400)).toEqual(a);
    expect(a.uplinks[0]!.ms).toBeGreaterThan(1);
    expect(mockLive(single, now).uplinks.map((u) => u.interface)).toEqual(['wwan']);
  });
});
