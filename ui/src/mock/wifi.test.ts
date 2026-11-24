// wifi scan (#45): the mock's `wifi.scan` / `wifi.advise` against the demo home (3 Wi-Fi networks on
// radio0 2.4 GHz ch 6, radio1 5 GHz ch 44 at 80 MHz, radio2 6 GHz ch 37), like router/ucode/orbo-wifi.uc.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { channelsOf, score, widthOf } from './wifi';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

describe('wifi.scan', () => {
  it('scans the three radios of the demo home', async () => {
    const radios = unwrap(await b.wifi.scan());
    expect(radios.map((r) => [r.radio, r.band, r.channel, r.width, r.cached, r.skipped])).toEqual([
      ['radio0', '2g', 6, 20, false, undefined],
      ['radio1', '5g', 44, 80, false, undefined],
      ['radio2', '6g', 37, 160, false, undefined],
    ]);
    const [g2, g5] = radios;
    expect(g5!.results.filter((s) => s.channel === 44)).toHaveLength(1);
    expect(g5!.results.filter((s) => s.channel === 36)).toHaveLength(5);
    expect(g2!.results.filter((s) => s.channel === 6)).toHaveLength(7);
    expect(g2!.results.filter((s) => s.channel === 1)).toHaveLength(3);
    expect(g5!.scanned_at).toBe(Math.floor(clock.now() / 1000));
    expect(g5!.country).toBe('FR');
  });

  it('answers from the cache for 5 minutes; force rescans after 30 s', async () => {
    unwrap(await b.wifi.scan('radio1'));
    clock.advance(10_000);
    expect(unwrap(await b.wifi.scan('radio1', { force: true }))[0]).toMatchObject({ cached: true, age: 10 });
    clock.advance(25_000);
    expect(unwrap(await b.wifi.scan('radio1', { force: true }))[0]).toMatchObject({ cached: false, age: 0 });
    clock.advance(299_000);
    expect(unwrap(await b.wifi.scan('radio1'))[0]).toMatchObject({ cached: true, age: 299 });
    clock.advance(1_000);
    expect(unwrap(await b.wifi.scan('radio1'))[0]).toMatchObject({ cached: false });
  });

  it('never scans 5 GHz on a DFS channel, and says why', async () => {
    unwrap(
      await b.apply.stage([{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '100' } }]),
    );
    unwrap(await b.apply.apply());
    const [r] = unwrap(await b.wifi.scan('radio1', { force: true }));
    expect(r).toMatchObject({ radio: 'radio1', channel: 100, skipped: 'dfs', cached: false, results: [] });
    expect(r!.scanned_at).toBeUndefined();
    const [a] = unwrap(await b.wifi.advise('radio1'));
    expect(a).toMatchObject({ skipped: 'dfs', channels: [], networks: 0 });
    expect(a!.action).toBeUndefined();
  });

  it('reports a radio that is off as down', async () => {
    unwrap(
      await b.apply.stage([{ op: 'set', config: 'wireless', section: 'radio2', values: { disabled: '1' } }]),
    );
    unwrap(await b.apply.apply());
    const [r] = unwrap(await b.wifi.scan('radio2'));
    expect(r).toMatchObject({ radio: 'radio2', skipped: 'down', results: [] });
  });

  it('checks the radio argument', async () => {
    const bad = await b.wifi.scan('radio0; reboot');
    expect(!bad.ok && [bad.error.kind, bad.error.fields]).toEqual(['invalid', { radio: 'bad-name' }]);
    const missing = await b.wifi.advise('radio9');
    expect(!missing.ok && missing.error.kind).toBe('not-found');
  });

  it('needs a session', async () => {
    unwrap(await b.session.logout());
    const r = await b.wifi.scan();
    expect(!r.ok && r.error.kind).toBe('permission-denied');
  });
});

describe('wifi.advise', () => {
  it('matches the Wi-Fi board: keep 44 on 5 GHz, switch 2.4 GHz from 6 to 1', async () => {
    const [g2, g5, g6] = unwrap(await b.wifi.advise());
    expect(g5).toMatchObject({ radio: 'radio1', action: 'keep', reason: 'least-crowded', recommended: 44 });
    expect(g5!.channels.find((c) => c.channel === 44)).toMatchObject({
      networks: 1,
      current: true,
      recommended: true,
    });
    expect(g5!.channels.map((c) => c.channel)).toEqual([
      36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140,
    ]);
    expect(g5!.channels.find((c) => c.channel === 100)!.dfs).toBe(true);
    expect(g2).toMatchObject({ radio: 'radio0', action: 'switch', reason: 'less-crowded', recommended: 1 });
    expect(g2!.channels.filter((c) => c.candidate).map((c) => c.channel)).toEqual([1, 6, 11]);
    expect(g6).toMatchObject({ radio: 'radio2', action: 'keep', recommended: 37 });
    expect(g5!.networks).toBe(46);
    expect('results' in g5!).toBe(false);
  });
});

describe('scoring (same rules as router/lib/orbo/wifi.uc)', () => {
  it('widths and blocks', () => {
    expect(['HT20', 'VHT80', 'HE160', 'NOHT', undefined].map(widthOf)).toEqual([20, 80, 160, 20, 20]);
    expect(channelsOf('5g', 44, 80)).toEqual([36, 40, 44, 48]);
    expect(channelsOf('2g', 11, 40)).toEqual([7, 11]);
  });

  it('keeps a channel that is only slightly worse (hysteresis)', () => {
    const r = [{ bssid: '02:00:00:00:00:01', mode: 'Master', channel: 1, signal: -90 }];
    expect(score({ band: '2g', channel: 1, width: 20 }, r, [1, 6, 11])).toMatchObject({
      action: 'keep',
      reason: 'within-margin',
      recommended: 1,
    });
  });
});
