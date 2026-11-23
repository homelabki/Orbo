// speedtest (#61): the mock speed test follows the router's contract (one run at a time, phases and
// progress, results, grade thresholds, events, persistence) and seeds the QoS board's recent tests.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { t } from '../i18n';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { grade, RUN_S } from './speedtest';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

const nowS = () => Math.floor(clock.now() / 1000);

describe('speedtest', () => {
  it('starts idle with the QoS board history', async () => {
    const s = unwrap(await b.speedtest.status());
    expect(s.state).toBe('idle');
    expect(s.server).toBe('speed.cloudflare.com');
    expect(s.last).toMatchObject({ iface: 'wan', down_bps: 932_000_000, up_bps: 318_000_000, idle_ms: 8 });
    expect(s.last!.ts).toBe(nowS() - 32 * 60);
    expect(s.estimate.basis).toBe('last');
    // 10 s each way at 932 / 318 Mbit/s (download capped at 1000 MB), plus 5 %.
    expect(s.estimate.bytes).toBe(Math.floor((1000e6 + (318e6 / 8) * 10) * 1.05));

    const h = unwrap(await b.speedtest.history({ limit: 5 }));
    expect(h.map((r) => [r.iface, r.loaded_ms, r.grade, r.sqm])).toEqual([
      ['wan', 12, 'A', true],
      ['wan', 13, 'A', true],
      ['wan', 11, 'A', true],
      ['wan2', 21, 'A', true],
      ['wan', 94, 'C', false],
    ]);
    expect(h[4]!.bloat_ms).toBe(86);
  });

  it('runs one test at a time through the phases, then records it', async () => {
    const s0 = unwrap(await b.speedtest.start());
    expect(s0).toMatchObject({
      state: 'running',
      phase: 'starting',
      progress: 0,
      iface: 'wan',
      started: nowS(),
    });

    const again = await b.speedtest.start();
    expect(again.ok).toBe(false);
    if (!again.ok) expect(again.error.kind).toBe('conflict');

    clock.advance(10_000);
    const mid = unwrap(await b.speedtest.status());
    expect(mid.phase).toBe('download');
    expect(mid.progress).toBe(36);
    expect(mid.live?.idle_ms).toBe(8);
    expect(mid.live?.down_bps).toBeGreaterThan(0);

    clock.advance(RUN_S * 1000);
    const end = unwrap(await b.speedtest.status());
    expect(end.state).toBe('done');
    expect(end.progress).toBe(100);
    expect(end.last!.ts).toBe(s0.started);
    expect(end.last!.grade).toBe('A');
    expect(end.last!.down_bps).toBeGreaterThan(900e6);

    const h = unwrap(await b.speedtest.history());
    expect(h).toHaveLength(6);
    expect(h[0]).toEqual(end.last);

    const e = unwrap(await b.events.list({ type: ['system'] })).events[0]!;
    expect(e.key).toBe('events.speedtest.done');
    expect(t(e.key, e.params)).toMatch(
      /^Speed test on wan: 9\d\d(\.\d)? Mbps down, 3\d\d(\.\d)? Mbps up, bufferbloat grade A\.$/,
    );
  });

  it('cancels', async () => {
    unwrap(await b.speedtest.start());
    clock.advance(3000);
    expect(unwrap(await b.speedtest.cancel()).state).toBe('cancelled');
    clock.advance(RUN_S * 1000);
    expect(unwrap(await b.speedtest.status()).state).toBe('cancelled');
    expect(unwrap(await b.speedtest.history())).toHaveLength(5);
  });

  it('validates the line', async () => {
    const bad = await b.speedtest.start({ iface: 'lan' });
    expect(!bad.ok && bad.error.fields).toEqual({ iface: 'not-found' });
    const wan2 = unwrap(await b.speedtest.start({ iface: 'wan2' }));
    expect(wan2.iface).toBe('wan2');
    const lim = await b.speedtest.history({ limit: 0 });
    expect(!lim.ok && lim.error.fields).toEqual({ limit: 'out-of-range' });
  });

  it('settings and persistence (off by default)', async () => {
    const s = unwrap(await b.speedtest.settings());
    expect(s).toMatchObject({
      persist: false,
      db: '/etc/orbo/speedtest.json',
      duration: 10,
      streams: 4,
      limit_mb: 1000,
    });
    expect(s.lines.map((l) => [l.iface, l.primary])).toEqual([
      ['wan', true],
      ['wan2', false],
    ]);
    const on = unwrap(await b.speedtest.configure({ persist: true }));
    expect(on.persist).toBe(true);
    expect(on.saved_at).toBe(nowS());
    expect(unwrap(await b.speedtest.configure({ persist: false })).saved_at).toBeUndefined();
  });

  it('grades like the router', () => {
    expect([0, 29, 30, 59, 60, 199, 200, 399, 400].map(grade)).toEqual([
      'A',
      'A',
      'B',
      'B',
      'C',
      'C',
      'D',
      'D',
      'F',
    ]);
  });

  it('has en.json strings for its events', () => {
    expect(t('events.speedtest.failed', { iface: 'wan', reason: 'unreachable' })).toBe(
      'Speed test on wan did not finish (unreachable).',
    );
  });
});
