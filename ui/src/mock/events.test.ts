// events (#63): the mock event log, its agreement with the router's keys, and en.json coverage.
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { beforeEach, describe, expect, it } from 'vitest';
import { eventArgs } from '../api/backend';
import { unwrap } from '../api/errors';
import en from '../i18n/en.json';
import { t } from '../i18n';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { CLIENTS } from './fixtures';
import { EVENT_TYPES, seededEvents } from './events';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const repo = (p: string) => readFileSync(resolve(root, p), 'utf8');
const dict = en as Record<string, string>;

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

const nowS = () => Math.floor(clock.now() / 1000);

describe('events.list', () => {
  it('returns the Logs board day, newest first', async () => {
    const r = unwrap(await b.events.list());
    expect(r.more).toBe(false);
    expect(r.events.map((e) => e.key)).toEqual([
      'events.dhcp.lease',
      'events.dhcp.lease',
      'events.firewall.blocked',
      'events.apply.kept.one',
      'events.wan.online',
      'events.wan.offline',
      'events.dhcp.lease',
      'events.update.available',
      'events.system.backup',
      'events.apply.kept.labels',
    ]);
    // 13:58 on the board is 4 minutes before the demo's 14:02.
    expect(r.events[0]!.ts).toBe(nowS() - 4 * 60);
    expect(t(r.events[0]!.key, r.events[0]!.params)).toBe('Pixel-8 got 192.168.1.61.');
    expect(t(r.events[2]!.key, r.events[2]!.params)).toBe(
      'Firewall blocked 3 attempts on port 23 from 45.9.20.4.',
    );
  });

  it('uses the demo clients', async () => {
    const macs = new Set(CLIENTS.map((c) => c.mac.toLowerCase()));
    for (const e of unwrap(await b.events.list()).events) if (e.mac) expect(macs).toContain(e.mac);
    const ipad = CLIENTS.find((c) => c.name === 'Kids iPad')!;
    const r = unwrap(await b.events.list({ client: ipad.mac }));
    expect(r.events.map((e) => e.type)).toEqual(['dhcp']);
  });

  it('filters by type, since and limit', async () => {
    const wan = unwrap(await b.events.list({ type: 'wan-failover' }));
    expect(wan.events.map((e) => e.severity)).toEqual(['success', 'warning']);
    const two = unwrap(await b.events.list({ type: ['dhcp', 'update'] }));
    expect(two.events).toHaveLength(4);
    const recent = unwrap(await b.events.list({ since: nowS() - 30 * 60 }));
    expect(recent.events).toHaveLength(3);
    const limited = unwrap(await b.events.list({ limit: 2 }));
    expect(limited).toMatchObject({ more: true });
    expect(limited.events).toHaveLength(2);
  });

  it('refuses bad filters like the router', async () => {
    const r = await b.events.list({ type: ['dhcp', 'nope' as never], client: 'x', limit: 501 });
    expect(!r.ok && r.error).toMatchObject({
      kind: 'invalid',
      call: 'orbo.events.list',
      fields: { 'type.1': 'bad-value', client: 'bad-value', limit: 'out-of-range' },
    });
  });

  it('records safe apply: started, then kept', async () => {
    unwrap(
      await b.apply.stage(
        [{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '36' } }],
        'Channel',
      ),
    );
    unwrap(await b.apply.apply(60));
    clock.advance(6000);
    unwrap(await b.apply.keep());
    const r = unwrap(await b.events.list({ type: 'apply', since: nowS() - 60 }));
    expect(r.events.map((e) => [e.key, e.params.changes])).toEqual([
      ['events.apply.kept.one', 1],
      ['events.apply.started.one', 1],
    ]);
    expect(r.events[1]!.params.timeout).toBe(60);
    expect(r.events.every((e) => /^r[0-9a-f]{8}$/.test(e.id))).toBe(true);
  });

  it('records an automatic rollback as a warning', async () => {
    b.demo.failNextApply('dns');
    unwrap(await b.apply.stage([{ op: 'set', config: 'dhcp', section: 'lan', values: { leasetime: '1h' } }]));
    unwrap(await b.apply.apply(60));
    for (let i = 0; i < 30; i++) {
      clock.advance(1000);
      await b.apply.status();
    }
    const r = unwrap(await b.events.list({ type: 'apply', since: nowS() - 120 }));
    expect(r.events[0]).toMatchObject({
      key: 'events.apply.rolled-back.one',
      severity: 'warning',
      params: { reason: 'check:dns' },
    });
  });
});

describe('events.summary', () => {
  it('counts the last 24 h and picks the dashboard alerts', async () => {
    const s = unwrap(await b.events.summary());
    expect(s.since).toBe(nowS() - 86400);
    expect(s.total).toBe(10);
    expect(s.by_type).toMatchObject({ dhcp: 3, 'wan-failover': 2, 'firewall-block': 1, apply: 2 });
    expect(s.alerts.map((e) => e.key)).toEqual(['events.wan.offline', 'events.update.available']);
  });

  it('takes a since', async () => {
    expect(unwrap(await b.events.summary(nowS() - 15 * 60)).total).toBe(2);
    const r = await b.events.summary(-1);
    expect(!r.ok && r.error.kind).toBe('invalid');
  });
});

describe('router backend arguments', () => {
  it('always sends type as an array', () => {
    expect(eventArgs({})).toEqual({});
    expect(eventArgs({ type: 'dhcp', client: 'AA:BB:CC:DD:EE:FF', since: 5, limit: 10 })).toEqual({
      type: ['dhcp'],
      client: 'AA:BB:CC:DD:EE:FF',
      since: 5,
      limit: 10,
    });
  });
});

describe('event keys', () => {
  it('every key the router can produce has an English string', () => {
    const src = repo('router/lib/orbo/events.uc');
    const keys = new Set([...src.matchAll(/'(events\.[a-z0-9.-]+)'/g)].map((m) => m[1]!));
    // Firewall keys are built from parts: events.firewall.{blocked,blocked-any}{,-one}.
    for (const k of ['blocked', 'blocked-any', 'blocked-one', 'blocked-any-one'])
      keys.add(`events.firewall.${k}`);
    expect(keys.size).toBeGreaterThan(15);
    for (const k of keys) expect(dict[k], k).toBeTypeOf('string');
  });

  it("keeps the board's today on the start's day at any hour (#333)", () => {
    for (const [h, m] of [
      [0, 0],
      [0, 2],
      [3, 30],
      [10, 31],
      [14, 2],
      [23, 59],
    ] as const) {
      const start = new Date(2026, 11, 6, h, m, 0).getTime();
      const midnight = new Date(2026, 11, 6).getTime() / 1000;
      const evs = seededEvents(start);
      const today = evs.filter((e) => e.ts >= midnight);
      expect(today, `${h}:${m}`).toHaveLength(9);
      for (const e of today) expect(e.ts).toBeLessThanOrEqual(start / 1000);
      expect(evs[0]!.ts, `${h}:${m}`).toBeLessThan(midnight);
      expect(evs[0]!.ts).toBeGreaterThanOrEqual(midnight - 86400);
      const ts = evs.map((e) => e.ts);
      expect(ts).toEqual([...ts].sort((a, b) => a - b));
    }
  });

  it('every mock event renders without leftover placeholders', () => {
    for (const e of seededEvents(Date.now())) expect(t(e.key, e.params)).not.toMatch(/\{\w+\}/);
  });

  it('the event types match the router', () => {
    const m = /^const TYPES = \[([^\]]*)\]/m.exec(repo('router/lib/orbo/events.uc'));
    const types = [...(m?.[1] ?? '').matchAll(/'([\w-]+)'/g)].map((x) => x[1]);
    expect(types).toEqual(EVENT_TYPES);
  });
});
