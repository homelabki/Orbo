// Wi-Fi quality per device (#355): the mock's `orbo.wifi quality` and the chart's layout.
import { describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { linkLabel, wifiSeries } from '../routes/clients/wifi-quality';
import { createMockBackend } from './backend';
import { manualClock } from './clock';
import { verdict } from './wifiquality';

async function backend() {
  const b = createMockBackend({ clock: manualClock() });
  unwrap(await b.session.login('root', 'anything'));
  return b;
}

describe('orbo.wifi quality', () => {
  it('lists the Wi-Fi devices, the worst first', async () => {
    const q = unwrap(await (await backend()).wifi.quality());
    expect(q.devices).toHaveLength(19);
    expect(q.devices[0]!.verdict).toBe('weak');
    expect(q.devices.at(-1)!.verdict).toBe('good');
    expect(q.devices[0]).not.toHaveProperty('points');
  });

  it('answers one device with its day and moves; a wired one has none', async () => {
    const b = await backend();
    const d = unwrap(await b.wifi.qualityOf('3c:22:fb:90:11:ae')).device!;
    expect(d.points).toHaveLength(288);
    expect(d.history.map((m) => [m.from.band, m.to.band])).toEqual([
      ['5g', '2g'],
      ['2g', '5g'],
    ]);
    expect(unwrap(await b.wifi.qualityOf('00:11:32:8E:4F:02')).device).toBeNull();
    expect(await b.wifi.qualityOf('nope')).toMatchObject({
      ok: false,
      error: { fields: { mac: 'bad-value' } },
    });
  });

  it('names the access point once one follows this router', async () => {
    const b = await backend();
    unwrap(await b.wifiSync.addPeer('Attic'));
    const d = unwrap(await b.wifi.qualityOf('3C:22:FB:90:11:AE')).device!;
    expect(d.history[0]!.to).toMatchObject({ band: '5g', ap: 'Attic' });
    expect(linkLabel(d.history[0]!.to, true)).toBe('Attic, 5 GHz');
    expect(linkLabel(d.history[0]!.from, true)).toBe('This router, 5 GHz');
    expect(linkLabel(d.history[0]!.from, false)).toBe('5 GHz');
  });

  it('verdicts as the router', () => {
    const n = (c: number, v: number) => Array.from({ length: c }, () => v);
    expect(verdict(n(2, -50))).toBeNull();
    expect(verdict(n(10, -50))).toBe('good');
    expect(verdict(n(10, -65))).toBe('fair');
    expect(verdict([...n(7, -50), ...n(3, -80)])).toBe('spotty');
    expect(verdict(n(10, -80))).toBe('weak');
  });
});

describe('wifiSeries', () => {
  it('places points by time and leaves gaps', () => {
    const now = 1_795_350_120;
    const slot = now - (now % 300);
    const p = (t: number, signal: number) => ({ t, signal, rx: 10, tx: 20 });
    const s = wifiSeries([p(slot - 86_400, -50), p(slot - 600, -60), p(slot, -70)], now, 300);
    expect(s.signal).toHaveLength(288);
    expect(s.signal.slice(-3)).toEqual([40, NaN, 30]);
    expect(s.signal[0]).toBeNaN();
    expect(s.tx.at(-1)).toBe(20);
    expect(s.labels).toHaveLength(5);
  });
});
