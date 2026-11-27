// fleet (#79): the Routers screen model.
import { describe, expect, it } from 'vitest';
import type { FleetOverview, Result } from '$api';
import {
  BADGE,
  addressError,
  ago,
  classify,
  displayName,
  fieldError,
  loadStore,
  memoryPct,
  openUrl,
  saveStore,
  selfOverview,
  sessionLost,
  shareOn,
  shareOps,
  STORE_KEY,
} from './model';

const OV: FleetOverview = {
  hostname: 'garage',
  model: 'Demo',
  version: '25.12.0',
  uptime: 60,
  memory: { total: 1000, available: 250 },
  clients: 3,
  internet: true,
};
const fail = (
  kind: 'network' | 'timeout' | 'session-expired' | 'permission-denied',
): Result<FleetOverview> => ({
  ok: false,
  error: { kind, message: kind },
});

describe('classify', () => {
  it('an overview means signed in, and seen now', () => {
    expect(classify({ ok: true, data: OV }, 'http:', 5)).toEqual({
      state: 'signed-in',
      overview: OV,
      seen: 5,
    });
  });

  it('any other answer means reachable but signed out', () => {
    expect(classify(fail('session-expired'), 'http:', 5)).toEqual({ state: 'signed-out', seen: 5 });
    expect(classify(fail('permission-denied'), 'https:', 5)).toEqual({ state: 'signed-out', seen: 5 });
  });

  it('a network error: unreachable over HTTP, certificate over HTTPS; last seen kept', () => {
    expect(classify(fail('network'), 'http:', 9, { state: 'signed-in', seen: 4 })).toEqual({
      state: 'unreachable',
      seen: 4,
    });
    expect(classify(fail('timeout'), 'https:', 9)).toEqual({ state: 'certificate' });
  });

  it('forgets the session only when the router says so', () => {
    expect(sessionLost(fail('session-expired'))).toBe(true);
    expect(sessionLost(fail('permission-denied'))).toBe(true);
    expect(sessionLost(fail('network'))).toBe(false);
    expect(sessionLost({ ok: true, data: OV })).toBe(false);
  });

  it('has a badge for every state', () => {
    expect(Object.keys(BADGE).sort()).toEqual([
      'certificate',
      'checking',
      'signed-in',
      'signed-out',
      'unreachable',
    ]);
  });
});

describe('display', () => {
  it('names a router by the user, then by itself, then by address', () => {
    expect(displayName({ name: 'Garage', address: '192.168.1.2' }, OV)).toBe('Garage');
    expect(displayName({ name: '', address: '192.168.1.2' }, OV)).toBe('garage');
    expect(displayName({ name: '', address: '192.168.1.2' })).toBe('192.168.1.2');
  });

  it('memory in use and last seen', () => {
    expect(memoryPct(OV.memory)).toBe(75);
    expect(memoryPct({ total: 0, available: 0 })).toBe(0);
    expect(ago(1000, 1000 + 30_000)).toBe('just now');
    expect(ago(0, 5 * 60_000)).toBe('5 min ago');
    expect(ago(0, 3 * 3600_000)).toBe('3 h ago');
    expect(ago(0, 2 * 86400_000)).toBe('2 d ago');
  });

  it('opens the other router in the page scheme', () => {
    expect(openUrl('192.168.1.2', 'http:')).toBe('http://192.168.1.2:8888/');
    expect(openUrl('192.168.1.2', 'https:')).toBe('https://192.168.1.2:8889/');
  });

  it('this router from the dashboard calls', () => {
    const ov = selfOverview(
      {
        hostname: 'orbo-home',
        model: 'Orbo Demo AX3000',
        kernel: '',
        system: '',
        board_name: '',
        release: { distribution: 'OpenWrt', version: '25.12.0', revision: '', target: '', description: '' },
      },
      {
        localtime: 0,
        uptime: 100,
        load: [0, 0, 0],
        memory: { total: 100, free: 10, shared: 0, buffered: 5, cached: 15 },
      },
      [{ online: true }, { online: false }] as never,
      { uplinks: [{ up: false }, { up: true, mwan3: 'standby' }], modems: [] } as never,
    );
    expect(ov).toEqual({
      hostname: 'orbo-home',
      model: 'Orbo Demo AX3000',
      version: '25.12.0',
      uptime: 100,
      memory: { total: 100, available: 30 },
      clients: 1,
      internet: true,
    });
  });
});

describe('add and rename dialogs', () => {
  const list = [{ id: 'r1', name: 'Garage', address: '192.168.1.2', added: 0 }];
  it('checks the address before asking the router', () => {
    expect(addressError('', list)).toBe('Enter an address.');
    expect(addressError('http://x', list)).toMatch(/not an address/);
    expect(addressError(' 192.168.1.2 ', list)).toMatch(/already in the list/);
    expect(addressError('192.168.1.3', list)).toBeNull();
  });
  it('explains the router’s refusals', () => {
    expect(fieldError({ kind: 'invalid', message: 'm', fields: { address: 'too-many' } })).toMatch(
      /at most 32/,
    );
    expect(fieldError({ kind: 'invalid', message: 'm', fields: { name: 'bad-value' } })).toMatch(
      /control characters/,
    );
    expect(fieldError({ kind: 'unknown', message: 'disk full' })).toBe('disk full');
  });
});

describe('the tab store', () => {
  it('keeps sessions per address in sessionStorage, and survives junk', () => {
    const mem: Record<string, string> = {};
    const s = {
      getItem: (k: string) => mem[k] ?? null,
      setItem: (k: string, v: string) => void (mem[k] = v),
    };
    expect(loadStore(s)).toEqual({});
    saveStore({ '192.168.1.2': { session: 'abc', seen: 1 } }, s);
    expect(JSON.parse(mem[STORE_KEY]!)).toEqual({ '192.168.1.2': { session: 'abc', seen: 1 } });
    expect(loadStore(s)).toEqual({ '192.168.1.2': { session: 'abc', seen: 1 } });
    mem[STORE_KEY] = '[1]';
    expect(loadStore(s)).toEqual({});
    mem[STORE_KEY] = '{bad';
    expect(loadStore(s)).toEqual({});
  });
});

describe('let another Orbo router show this one', () => {
  it('is orbo.main.fleet_cors, off by default', () => {
    expect(shareOn(undefined)).toBe(false);
    expect(shareOn({ main: { '.type': 'orbo', '.name': 'main', fleet_cors: '1' } } as never)).toBe(true);
    expect(shareOps(true)).toEqual([
      { op: 'set', config: 'orbo', section: 'main', values: { fleet_cors: '1' } },
    ]);
    expect(shareOps(false)[0]).toMatchObject({ values: { fleet_cors: '0' } });
  });
});
