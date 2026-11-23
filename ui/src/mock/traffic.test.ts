// traffic (#41): the mock `orbo.traffic` agrees with the demo fixtures and the boards, and follows
// the router plugin's rules (ranges, steps, validation, persistence setting).
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { CLIENTS } from './fixtures';
import { parisOffset } from './runtime';
import { clientDay } from './traffic-history';

const GB = 1e9;
let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock(); // 22 Nov 2026, 14:02 in Paris
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

const sum = (a: number[]) => a.reduce((x, y) => x + y, 0);
const near = (a: number, b: number, tol = 0.002) => Math.abs(a - b) <= Math.abs(b) * tol + 1;

describe('summary', () => {
  it('matches the Traffic board: 58.2 GB in 24 h, 52.1 down and 6.1 up', async () => {
    const s = unwrap(await b.traffic.summary());
    expect(near(s.day.down, 52.1 * GB)).toBe(true);
    expect(near(s.day.up, 6.1 * GB)).toBe(true);
    expect(s.now).toBe(Math.floor(clock.now() / 1000));
    expect(s.source).toBe('nft');
  });

  it('keeps the rolling 24 h total at any time of day', async () => {
    for (let i = 0; i < 5; i++) {
      clock.advance(5 * 3600_000 + 17 * 60_000);
      unwrap(await b.session.login('root', 'x'));
      const s = unwrap(await b.traffic.summary());
      expect(near(s.day.down + s.day.up, 58.2 * GB)).toBe(true);
    }
  });

  it('busiest hour is 20:00-21:00, Paris time', async () => {
    const s = unwrap(await b.traffic.summary());
    const h = s.day.busiest_hour!;
    // 19:00 UTC = 20:00 in Paris in November.
    expect(new Date(h.start * 1000).getUTCHours()).toBe(19);
    expect(near(h.down + h.up, 6.4 * GB, 0.01)).toBe(true);
  });

  it('clients agree with the Clients fixture and come busiest first', async () => {
    const s = unwrap(await b.traffic.summary({ limit: 0 }));
    const withTraffic = CLIENTS.filter((c) => c.usage24h > 0);
    expect(s.clients_total).toBe(withTraffic.length);
    expect(s.clients.slice(0, 6).map((c) => c.id)).toEqual(withTraffic.slice(0, 6).map((c) => c.mac));
    const tv = s.clients[0]!;
    expect(tv).toMatchObject({ mac: '8C:79:F5:1A:22:41', ip: '192.168.1.42' });
    expect(near(tv.day.down + tv.day.up, 18.4 * GB)).toBe(true);
    expect(tv.day.down).toBeGreaterThan(tv.day.up * 30);
    expect(unwrap(await b.traffic.summary()).clients).toHaveLength(10);
  });

  it('networks add up to their clients, leaving a little for the router itself', async () => {
    const s = unwrap(await b.traffic.summary({ limit: 0 }));
    const net = (n: string) => s.interfaces.find((i) => i.name === n)!;
    expect(s.interfaces.map((i) => [i.name, i.role])).toEqual([
      ['guest', 'lan'],
      ['iot', 'lan'],
      ['lan', 'lan'],
      ['wan', 'wan'],
      ['wan2', 'wan'],
    ]);
    expect(net('lan').device).toBe('br-lan.1');
    const home = CLIENTS.filter((c) => c.network === 'lan').reduce((a, c) => a + clientDay(c).down, 0);
    expect(near(net('lan').day.down, home)).toBe(true);
    expect(near(net('lan').day.down + net('lan').day.up, 53.7 * GB, 0.01)).toBe(true);
    const networks = ['lan', 'guest', 'iot'].reduce((a, n) => a + net(n).day.down + net(n).day.up, 0);
    const router = s.day.down + s.day.up - networks;
    expect(router).toBeGreaterThan(1 * GB);
    expect(router).toBeLessThan(4 * GB);
  });

  it('30 days: about 1.4 TB, the busiest day is not today', async () => {
    const s = unwrap(await b.traffic.summary());
    expect(s.month.days).toBe(30);
    expect((s.month.down + s.month.up) / 1e12).toBeGreaterThan(1.3);
    expect((s.month.down + s.month.up) / 1e12).toBeLessThan(1.5);
    expect(near(s.month.busiest_day!.down + s.month.busiest_day!.up, 64.5 * GB, 0.03)).toBe(true);
    expect(s.month.busiest_day!.start).toBeLessThan(s.now - 86_400);
    expect(s.since).toBeLessThan(s.now - 29 * 86_400);
  });

  it('rate is the live WAN throughput, like "Download now"', async () => {
    const s = unwrap(await b.traffic.summary());
    const live = b.demo.wanRate();
    expect(s.rate.down * 8).toBeGreaterThan(live.down * 0.5);
    expect(s.rate.down * 8).toBeLessThan(live.down * 1.5);
  });

  it('refuses a bad limit', async () => {
    const r = await b.traffic.summary({ limit: 999 });
    expect(!r.ok && r.error).toMatchObject({ kind: 'invalid', fields: { limit: 'out-of-range' } });
  });
});

describe('series', () => {
  it('defaults to the total over 24 h per hour', async () => {
    const s = unwrap(await b.traffic.series());
    expect(s).toMatchObject({ scope: 'total', range: '24h', step: 3600 });
    expect(s.down).toHaveLength(24);
    expect(s.start % 3600).toBe(0);
    expect(near(sum(s.down) + sum(s.up), 58.2 * GB, 0.1)).toBe(true);
    // Today's open hour only counts the 2 minutes so far.
    expect(s.down[23]!).toBeLessThan(s.down[22]! / 10);
  });

  it('the last hour per minute comes from the live counters', async () => {
    const s = unwrap(await b.traffic.series({ scope: 'interface', id: 'wan', range: '1h' }));
    expect(s.step).toBe(60);
    expect(s.down).toHaveLength(60);
    const mbit = (s.down[50]! * 8) / 60 / 1e6;
    expect(mbit).toBeGreaterThan(100);
    expect(mbit).toBeLessThan(600);
  });

  it('clients per 5 minutes, and per day over 30 days', async () => {
    const tv = '8C:79:F5:1A:22:41';
    const five = unwrap(await b.traffic.series({ scope: 'client', id: tv, range: '24h', step: 300 }));
    expect(five.down).toHaveLength(288);
    expect(near(sum(five.down) + sum(five.up), 18.4 * GB, 0.1)).toBe(true);
    const month = unwrap(await b.traffic.series({ scope: 'client', id: tv, range: '30d' }));
    expect(month.step).toBe(86400);
    expect(month.down).toHaveLength(30);
    // Local midnight in Paris.
    expect(new Date((month.start + parisOffset(month.start * 1000)) * 1000).getUTCHours()).toBe(0);
    expect(unwrap(await b.traffic.series({ scope: 'client', id: tv, range: '1h' })).step).toBe(300);
  });

  it('the 30-day bars follow the Traffic board', async () => {
    const s = unwrap(await b.traffic.series({ range: '30d' }));
    const gb = s.down.map((d, i) => (d + s.up[i]!) / GB);
    expect(Math.max(...gb.slice(0, 29))).toBeGreaterThan(62);
    expect(Math.min(...gb.slice(0, 28))).toBeGreaterThan(30);
    expect(gb[29]!).toBeLessThan(40); // today so far
  });

  it('validates like the router', async () => {
    const bad = async (q: Parameters<MockBackend['traffic']['series']>[0]) => {
      const r = await b.traffic.series(q);
      return !r.ok && r.error.fields;
    };
    expect(await bad({ scope: 'interface' })).toEqual({ id: 'required' });
    expect(await bad({ scope: 'client', id: 'x', range: '24h', step: 60 })).toEqual({ step: 'bad-value' });
    expect(await bad({ range: '30d', step: 60 })).toEqual({ step: 'bad-value' });
  });

  it('an unknown id is all zeros', async () => {
    const s = unwrap(await b.traffic.series({ scope: 'client', id: 'AA:BB:CC:DD:EE:FF' }));
    expect(sum(s.down)).toBe(0);
  });
});

describe('settings', () => {
  it('the demo home keeps history; turning it off drops the saved file', async () => {
    const s = unwrap(await b.traffic.settings());
    expect(s).toMatchObject({
      persist: true,
      save_interval: 3600,
      cron: true,
      nlbwmon: false,
      source: 'nft',
    });
    expect(s.saved_at! % 3600).toBe(0);
    const off = unwrap(await b.traffic.configure({ persist: false }));
    expect(off.persist).toBe(false);
    expect(off.saved_at).toBeUndefined();
    expect(unwrap(await b.traffic.settings()).persist).toBe(false);
  });

  it('nlbwmon takes over the per-client counters once installed', async () => {
    unwrap(await b.features.install('nlbwmon'));
    clock.advance(10_000);
    unwrap(await b.features.list());
    expect(unwrap(await b.traffic.settings())).toMatchObject({ nlbwmon: true, source: 'nlbwmon' });
    expect(unwrap(await b.traffic.summary()).source).toBe('nlbwmon');
  });

  it('configure needs a boolean', async () => {
    const r = await b.traffic.configure({} as { persist: boolean });
    expect(!r.ok && r.error.fields).toEqual({ persist: 'required' });
  });
});
