// wi-fi sync (#354): `orbo.wifisync` in the mock, on the main router and on an access point.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { WIFI_PASSWORD } from './fixtures';
import { decodeCode, encodeCode } from './wifisync';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
});

const fields = async (r: Promise<{ ok: boolean; error?: { fields?: unknown } }>) => (await r).error?.fields;

async function accessPoint() {
  const plan = unwrap(await b.wizard.defaults());
  plan.internet = { mode: 'ap', uplinks: [] };
  unwrap(await b.wizard.stage(plan));
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
}

describe('main router', () => {
  it('adds an access point with a code, shows it once heard, removes it', async () => {
    expect(unwrap(await b.wifiSync.status())).toEqual({
      role: 'main',
      peers: [],
      unsupported: [],
      ready: true,
    });
    const r = unwrap(await b.wifiSync.addPeer(' Attic '));
    const code = decodeCode(r.code)!;
    expect(code.i).toBe(r.id);
    expect(r.code).not.toContain(WIFI_PASSWORD);
    expect(r.status.peers).toMatchObject([{ name: 'Attic', state: 'never' }]);
    expect(JSON.stringify(r.status)).not.toContain(code.k);
    clock.advance(61_000);
    expect(unwrap(await b.wifiSync.status()).peers).toMatchObject([{ state: 'ok' }]);
    expect(unwrap(await b.wifiSync.removePeer(r.id)).peers).toEqual([]);
    expect(await b.wifiSync.removePeer(r.id)).toMatchObject({ ok: false, error: { kind: 'not-found' } });
  });

  it('refuses no name, a name twice, and following another router', async () => {
    expect(await fields(b.wifiSync.addPeer('  '))).toEqual({ name: 'required' });
    unwrap(await b.wifiSync.addPeer('Attic'));
    expect(await fields(b.wifiSync.addPeer('Attic'))).toEqual({ name: 'exists' });
    expect(await fields(b.wifiSync.join('ORBOW1-x'))).toEqual({ role: 'not-allowed' });
  });
});

describe('access point', () => {
  it('follows the router of a code, then stops', async () => {
    await accessPoint();
    expect(unwrap(await b.wifiSync.status())).toEqual({ role: 'follower' });
    expect(await fields(b.wifiSync.addPeer('x'))).toEqual({ role: 'not-allowed' });
    expect(await fields(b.wifiSync.join('ORBO1-abc'))).toEqual({ code: 'bad-value' });
    const code = encodeCode({
      v: 1,
      i: '0123456789abcdef',
      k: 'a1'.repeat(32),
      a: '192.168.1.1',
      p: 8888,
      h: 'Orbo Main',
    });
    const st = unwrap(await b.wifiSync.join(code));
    expect(st.link).toEqual({ address: '192.168.1.1', main: 'Orbo Main', state: 'pending' });
    clock.advance(4000);
    expect(unwrap(await b.wifiSync.status()).link?.state).toBe('ok');
    expect(unwrap(await b.wifiSync.leave()).link).toBeUndefined();
  });
});

describe('access point updates (#394)', () => {
  it('updates those that allow it, one at a time, and says which are too old', async () => {
    const ids: string[] = [];
    for (const n of ['One', 'Two', 'Three', 'Four']) ids.push(unwrap(await b.wifiSync.addPeer(n)).id);
    clock.advance(61_000);
    const u = unwrap(await b.wifiSync.updates());
    expect(u.peers?.map((p) => p.updates)).toEqual(['on', 'off', 'old', 'on']);
    expect(u.peers?.[0]).toMatchObject({ behind: true, away: false });
    expect(await fields(b.wifiSync.updatesStart([ids[1]!]))).toEqual({ ids: 'off' });
    expect(await fields(b.wifiSync.updatesStart([]))).toEqual({ ids: 'required' });
    const states = async () => unwrap(await b.wifiSync.updates()).queue?.items.map((i) => i.state);
    unwrap(await b.wifiSync.updatesStart([ids[0]!, ids[3]!]));
    clock.advance(30_000);
    expect(await states()).toEqual(['running', 'waiting']);
    expect(await b.wifiSync.updatesStart([ids[0]!])).toMatchObject({ error: { kind: 'conflict' } });
    expect(unwrap(await b.wifiSync.updatesStop()).queue?.state).toBe('stopping');
    clock.advance(40_000);
    const end = unwrap(await b.wifiSync.updates());
    expect([end.queue?.state, end.peers?.[0]?.behind, end.peers?.[3]?.behind]).toEqual([
      'cancelled',
      false,
      true,
    ]);
  });

  it('is off on an access point until turned on there', async () => {
    await accessPoint();
    expect(await b.wifiSync.updatesAllow(true)).toMatchObject({ error: { kind: 'not-found' } });
    const code = { v: 1, i: '0123456789abcdef', k: 'a1'.repeat(32), a: '192.168.1.1', p: 8888 } as const;
    unwrap(await b.wifiSync.join(encodeCode(code)));
    expect(unwrap(await b.wifiSync.updates()).link).toEqual({ main: '192.168.1.1', allowed: false });
    expect(unwrap(await b.wifiSync.updatesAllow(true)).link?.allowed).toBe(true);
    expect(await fields(b.wifiSync.updatesStart(['x']))).toEqual({ role: 'not-allowed' });
  });
});
