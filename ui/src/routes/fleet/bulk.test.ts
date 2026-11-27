// fleet bulk (#172): the bulk orchestration against the demo's Garage and against failing routers.
import { describe, expect, it } from 'vitest';
import type { ApplyStatus, Result, UciConfig } from '$api';
import type { FleetMember } from '$api/contract';
import * as fm from '../../mock/fleet';
import { applyOne, bulkOps, finished, keyOk, runAll, upgradeOne, type BulkProgress } from './bulk';

/** Garage from the demo, on a manual clock that `sleep` moves forward. */
function garage() {
  let now = 1_800_000_000_000;
  const f = fm.initialFleet(now);
  const login = fm.login(f, fm.GARAGE, 'root', 'pw', now, 1);
  if (!login.ok) throw new Error('login');
  const session = login.data.session;
  const run: fm.MemberRun = async (_name, fn) => {
    const r = fm.onMember(f, fm.GARAGE, session, now, fn);
    return r.ok ? { ok: true, data: r.data } : { ok: false, error: r.issue };
  };
  const o = { now: () => now, sleep: async (ms: number) => void (now += ms) };
  const ping = async (): Promise<Result<unknown>> => {
    const r = fm.overview(f, fm.GARAGE, session, now, now);
    return r.ok ? { ok: true, data: r.data } : { ok: false, error: r.issue };
  };
  return { f, m: fm.memberApi(() => f, run), o, ping };
}

const steps = () => {
  const seen: string[] = [];
  return { seen, on: (p: BulkProgress) => seen.push(p.step) };
};

describe('bulkOps', () => {
  const wireless: UciConfig = {
    a: {
      '.anonymous': false,
      '.type': 'wifi-iface',
      '.name': 'a',
      mode: 'ap',
      ssid: 'Home',
      key: 'old-pass1',
      encryption: 'psk2',
      network: 'lan',
    },
    b: {
      '.anonymous': false,
      '.type': 'wifi-iface',
      '.name': 'b',
      mode: 'ap',
      ssid: 'Open',
      encryption: 'none',
      network: 'guest',
    },
  };
  it('sets the key on every access point of the network with that name', () => {
    expect(bulkOps({ kind: 'wifi-key', ssid: 'Home', key: 'new-pass12' }, wireless)).toEqual([
      { op: 'set', config: 'wireless', section: 'a', values: { key: 'new-pass12' } },
    ]);
    expect(bulkOps({ kind: 'wifi-key', ssid: 'Home', key: 'old-pass1' }, wireless)).toEqual([]);
  });
  it('no match: a missing or open network', () => {
    expect(bulkOps({ kind: 'wifi-key', ssid: 'Nope', key: 'new-pass12' }, wireless)).toBeNull();
    expect(bulkOps({ kind: 'wifi-key', ssid: 'Open', key: 'new-pass12' }, wireless)).toBeNull();
  });
  it('time zone: zonename and timezone, the host name untouched', () => {
    const system: UciConfig = {
      s: { '.anonymous': true, '.type': 'system', '.name': 's', hostname: 'x', zonename: 'UTC' },
    };
    expect(bulkOps({ kind: 'timezone', zonename: 'Europe/Paris', tz: 'CET' }, system)).toEqual([
      { op: 'set', config: 'system', section: 's', values: { zonename: 'Europe/Paris', timezone: 'CET' } },
    ]);
    expect(bulkOps({ kind: 'timezone', zonename: 'UTC' }, system)).toEqual([]);
    expect(bulkOps({ kind: 'timezone', zonename: 'UTC' }, {})).toBeNull();
  });
  it('keyOk', () => {
    expect(keyOk('short')).toBe(false);
    expect(keyOk('long-enough')).toBe(true);
    expect(keyOk('a'.repeat(64))).toBe(true);
    expect(keyOk('z'.repeat(64))).toBe(false);
  });
});

describe('applyOne on Garage', () => {
  it('stages, applies, waits for the checks and keeps', async () => {
    const { m, o } = garage();
    const s = steps();
    const r = await applyOne(m, { kind: 'wifi-key', ssid: 'Orbo-Home', key: 'new-garage-pw' }, s.on, o);
    expect(r).toEqual({ step: 'done' });
    expect(s.seen).toEqual(['working', 'checking']);
    const w = await m.uci.get('wireless');
    expect(w.ok && w.data.home_2g!.key).toBe('new-garage-pw');
    const st = await m.apply.status();
    expect(st.ok && st.data.last?.outcome).toBe('kept');
    // Again: nothing to change.
    expect(await applyOne(m, { kind: 'wifi-key', ssid: 'Orbo-Home', key: 'new-garage-pw' }, s.on, o)).toEqual(
      {
        step: 'unchanged',
      },
    );
  });

  it('skips a router without that network', async () => {
    const { m, o } = garage();
    const r = await applyOne(m, { kind: 'wifi-key', ssid: 'Cottage', key: 'new-garage-pw' }, () => {}, o);
    expect(r.step).toBe('skipped');
    expect(r.detail).toContain('Cottage');
  });
});

/** A member whose apply goes wrong as told. */
function failing(status: () => Result<ApplyStatus>) {
  const calls: string[] = [];
  const okSt = (state: ApplyStatus['state']): Result<ApplyStatus> => ({
    ok: true,
    data: { state, changes: 1, checks: [] },
  });
  const m = {
    uci: {
      get: async () => ({
        ok: true,
        data: { s: { '.anonymous': true, '.type': 'system', '.name': 's', zonename: 'UTC' } },
      }),
    },
    apply: {
      stage: async () => (calls.push('stage'), okSt('staged')),
      apply: async () => (calls.push('apply'), okSt('confirming')),
      discard: async () => (calls.push('discard'), okSt('idle')),
      status: async () => (calls.push('status'), status()),
      keep: async () => (calls.push('keep'), okSt('idle')),
    },
  } as unknown as FleetMember;
  let now = 0;
  return { m, calls, o: { now: () => now, sleep: async (ms: number) => void (now += ms) } };
}

describe('applyOne never keeps a router in trouble', () => {
  const tz = { kind: 'timezone' as const, zonename: 'Europe/Paris' };

  it('stops answering: reverted, no keep', async () => {
    const { m, calls, o } = failing(() => ({ ok: false, error: { kind: 'network', message: 'x' } }));
    const r = await applyOne(m, tz, () => {}, o);
    expect(r.step).toBe('reverted');
    expect(calls.filter((c) => c === 'status')).toHaveLength(3);
    expect(calls).not.toContain('keep');
  });

  it('a check fails: reverted, no keep', async () => {
    const { m, calls, o } = failing(() => ({
      ok: true,
      data: { state: 'confirming', changes: 1, checks: [{ id: 'wan', status: 'fail' }] },
    }));
    expect((await applyOne(m, tz, () => {}, o)).step).toBe('reverted');
    expect(calls).not.toContain('keep');
  });

  it('checks never settle: reverted when the time runs out', async () => {
    const { m, calls, o } = failing(() => ({
      ok: true,
      data: { state: 'confirming', changes: 1, checks: [{ id: 'wan', status: 'pending' }] },
    }));
    expect((await applyOne(m, tz, () => {}, { ...o, timeout: 30 })).step).toBe('reverted');
    expect(calls).not.toContain('keep');
  });

  it('another change is waiting there: failed with a plain reason', async () => {
    const { m, o } = failing(() => ({ ok: true, data: { state: 'idle', changes: 0, checks: [] } }));
    m.apply.stage = async () => ({ ok: false, error: { kind: 'conflict', message: 'busy' } });
    const r = await applyOne(m, tz, () => {}, o);
    expect(r).toEqual({
      step: 'failed',
      detail: 'Another change is waiting for confirmation on this router.',
    });
  });
});

describe('upgradeOne on Garage', () => {
  it('uploads, checks, flashes keeping settings and waits until it is back', async () => {
    const { m, o, ping } = garage();
    const image = new Uint8Array(1024 * 1024 + 7);
    const s = steps();
    const r = await upgradeOne(m, image, ping, s.on, o);
    expect(r.step).toBe('done');
    expect(s.seen).toContain('uploading');
    expect(s.seen).toContain('checking');
    expect(s.seen.at(-1)).toBe('restarting');
    // Back, with every session there gone.
    expect((await ping()).ok).toBe(false);
  });

  it('an image that does not fit is skipped, never flashed', async () => {
    const { m, o, ping } = garage();
    const r = await upgradeOne(m, new Uint8Array(1000), ping, () => {}, o);
    expect(r.step).toBe('skipped');
    expect(r.detail).toContain('does not fit');
    const st = await m.maintenance.status();
    expect(st.ok && st.data.upload).toBeNull();
  });

  it('a router that does not come back is reported', async () => {
    const { m, o } = garage();
    const down = async (): Promise<Result<unknown>> => ({
      ok: false,
      error: { kind: 'network', message: 'x' },
    });
    const r = await upgradeOne(m, new Uint8Array(1024 * 1024), down, () => {}, o);
    expect(r.step).toBe('failed');
  });
});

describe('runAll', () => {
  it('one router after the other, every step reported', async () => {
    const log: string[] = [];
    await runAll(
      ['a', 'b'],
      async (x, on) => (on({ step: 'working' }), { step: x === 'a' ? 'done' : 'skipped' }),
      (x, p) => log.push(`${x}:${p.step}`),
    );
    expect(log).toEqual(['a:waiting', 'b:waiting', 'a:working', 'a:done', 'b:working', 'b:skipped']);
    expect(finished([{ step: 'done' }, { step: 'reverted' }])).toBe(true);
    expect(finished([{ step: 'done' }, { step: 'checking' }])).toBe(false);
  });
});
