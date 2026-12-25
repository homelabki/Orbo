// channel plan (#356): `orbo.wifisync` plan / planLook / planSend in the mock.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { planOps, fullPowerOps, readRadios } from '../routes/wifi/model';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';

let clock: ManualClock;
let b: MockBackend;
let id: string;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
  id = unwrap(await b.wifiSync.addPeer('Attic')).id;
});

describe('channel plan', () => {
  it('says nothing before it is asked, then waits for the access points', async () => {
    expect(unwrap(await b.wifiSync.plan())).toEqual({ waiting: false, routers: [] });
    const p = unwrap(await b.wifiSync.planLook());
    expect(p.waiting).toBe(true);
    expect(p.routers.map((r) => r.state)).toEqual(['ok', 'waiting']);
    expect(p.routers.flatMap((r) => r.radios).some((r) => r.to)).toBe(false);
    clock.advance(16_000);
    const q = unwrap(await b.wifiSync.plan());
    expect(q.waiting).toBe(false);
    expect(q.routers[1]!.radios.find((r) => r.band === '5g')).toMatchObject({
      channel: 44,
      with: [q.routers[0]!.name],
      to: { channel: 36, width: 40 },
    });
    clock.advance(3_600_000);
    unwrap(await b.session.login('root', 'anything'));
    expect(unwrap(await b.wifiSync.plan()).routers).toEqual([]);
  });

  it('applies on an access point what is sent, and is then satisfied', async () => {
    unwrap(await b.wifiSync.planLook());
    clock.advance(16_000);
    const r = unwrap(await b.wifiSync.plan()).routers[1]!;
    const radios = r.radios.filter((x) => x.to).map((x) => ({ radio: x.radio, ...x.to }));
    expect(unwrap(await b.wifiSync.planSend(id, radios)).routers[1]!.order).toBe('sent');
    clock.advance(21_000);
    const after = unwrap(await b.wifiSync.plan()).routers[1]!;
    expect(after.order).toBe('ok');
    expect(after.radios.some((x) => x.to)).toBe(false);
  });

  it('refuses an unknown access point or radio', async () => {
    unwrap(await b.wifiSync.planLook());
    clock.advance(16_000);
    expect(await b.wifiSync.planSend('nope', [])).toMatchObject({ ok: false, error: { kind: 'not-found' } });
    expect(await b.wifiSync.planSend(id, [{ radio: 'radio9', channel: 1, width: 20 }])).toMatchObject({
      ok: false,
      error: { kind: 'invalid', fields: { radios: 'radio' } },
    });
  });

  it("builds this router's own changes, keeping the mode family", () => {
    const cfg = {
      wireless: {
        radio1: {
          '.type': 'wifi-device',
          '.name': 'radio1',
          '.anonymous': false,
          band: '5g',
          channel: 'auto',
          htmode: 'HE80',
          txpower: '20',
        },
      },
    };
    const at = { radio: 'radio1', band: '5g', channel: 36, width: 80 } as const;
    expect(planOps(cfg, [{ ...at, to: { channel: 44, width: 40, power: 14 } }])).toMatchObject([
      { op: 'set', section: 'radio1', values: { channel: '44', htmode: 'HE40', txpower: '14' } },
    ]);
    expect(planOps(cfg, [{ ...at, to: { power: 14 } }])).toMatchObject([{ values: { txpower: '14' } }]);
    expect(planOps(cfg, [at])).toEqual([]);
    expect(fullPowerOps(cfg, readRadios(cfg)[0]!)).toMatchObject([{ values: { txpower: '' } }]);
  });
});
