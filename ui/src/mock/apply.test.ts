import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import type { ChangeOp } from '../api/types';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';

const channel44: ChangeOp = { op: 'set', config: 'wireless', section: 'radio1', values: { channel: '36' } };
const guestOff: ChangeOp = { op: 'set', config: 'wireless', section: 'guest_2g', values: { disabled: '1' } };

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'demo'));
});

const sec = (n: number) => clock.advance(n * 1000);
const channel = async () => unwrap(await b.uci.section('wireless', 'radio1')).channel;
const runningChannel = async () => unwrap(await b.wireless.status()).radio1!.config.channel;

describe('safe apply', () => {
  it('starts idle with no checks', async () => {
    expect(unwrap(await b.apply.status())).toEqual({ state: 'idle', changes: 0, checks: [] });
  });

  it('stage → diff → apply → checks go ok over ~3 s → keep', async () => {
    const staged = unwrap(await b.apply.stage([channel44], '5 GHz channel'));
    expect(staged).toMatchObject({ state: 'staged', changes: 1, checks: [] });
    unwrap(await b.apply.stage([guestOff], 'Guest network'));

    expect(unwrap(await b.apply.diff())).toEqual([
      {
        config: 'wireless',
        op: 'set',
        section: 'radio1',
        option: 'channel',
        value: '36',
        label: '5 GHz channel',
      },
      {
        config: 'wireless',
        op: 'set',
        section: 'guest_2g',
        option: 'disabled',
        value: '1',
        label: 'Guest network',
      },
    ]);
    // Staged changes show in uci get, not in what the router runs.
    expect(await channel()).toBe('36');
    expect(await runningChannel()).toBe('44');

    const applied = unwrap(await b.apply.apply());
    expect(applied).toMatchObject({ state: 'confirming', changes: 2, timeout: 60, seconds_left: 60 });
    expect(applied.checks.map((c) => c.status)).toEqual(['pending', 'pending', 'pending', 'pending']);
    expect(await runningChannel()).toBe('36');

    sec(1.6);
    const mid = unwrap(await b.apply.status());
    expect(mid.checks.map((c) => `${c.id}:${c.status}`)).toEqual([
      'wan:ok',
      'lan:ok',
      'ui:pending',
      'dns:pending',
    ]);
    expect(mid.seconds_left).toBe(59);

    sec(1.5);
    const done = unwrap(await b.apply.status());
    expect(done.checks.every((c) => c.status === 'ok')).toBe(true);
    expect(done.seconds_left).toBe(57);

    const kept = unwrap(await b.apply.keep());
    expect(kept).toMatchObject({ state: 'idle', changes: 0, last: { outcome: 'kept', changes: 2 } });
    expect(await channel()).toBe('36');
    expect(await runningChannel()).toBe('36');
    expect(unwrap(await b.apply.diff())).toEqual([]);

    // Kept for good: no rollback later.
    sec(120);
    expect(await channel()).toBe('36');
  });

  it('rolls back by itself at 0 with reason "timeout"', async () => {
    unwrap(await b.apply.stage([channel44]));
    const t0 = b.demo.now();
    unwrap(await b.apply.apply());
    sec(59);
    expect(unwrap(await b.apply.status())).toMatchObject({ state: 'confirming', seconds_left: 1 });
    expect(await channel()).toBe('36');

    sec(1);
    const s = unwrap(await b.apply.status());
    expect(s).toMatchObject({
      state: 'idle',
      changes: 0,
      checks: [],
      last: { outcome: 'rolled-back', reason: 'timeout', changes: 1, at: Math.floor((t0 + 60_000) / 1000) },
    });
    expect(await channel()).toBe('44');
    expect(await runningChannel()).toBe('44');
  });

  it('rolls back even if nobody polls during the countdown', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply(30));
    sec(600);
    expect(await channel()).toBe('44');
    expect(unwrap(await b.apply.status()).last).toMatchObject({ outcome: 'rolled-back', reason: 'timeout' });
  });

  it('honours a custom timeout and rejects one out of range', async () => {
    unwrap(await b.apply.stage([channel44]));
    const bad = await b.apply.apply(10);
    expect(!bad.ok && bad.error).toMatchObject({ kind: 'invalid', fields: { timeout: 'out-of-range' } });
    expect(unwrap(await b.apply.apply(120))).toMatchObject({ timeout: 120, seconds_left: 120 });
  });

  it('revert restores the previous config', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    sec(5);
    expect(unwrap(await b.apply.revert())).toMatchObject({ state: 'idle', last: { outcome: 'reverted' } });
    expect(await channel()).toBe('44');
  });

  it('a failed health check rolls back early with reason "check:<id>"', async () => {
    b.demo.failNextApply('ui');
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    sec(2.5);
    const s = unwrap(await b.apply.status());
    expect(s.state).toBe('rolling-back');
    expect(s.checks).toEqual([
      { id: 'wan', status: 'ok' },
      { id: 'lan', status: 'ok' },
      { id: 'ui', status: 'fail', detail: 'no-response' },
      { id: 'dns', status: 'skipped' },
    ]);
    expect((await b.apply.keep()).ok).toBe(false);
    sec(3);
    expect(unwrap(await b.apply.status())).toMatchObject({
      state: 'idle',
      last: { outcome: 'rolled-back', reason: 'check:ui' },
    });
    expect(await channel()).toBe('44');
  });

  it('refuses to stage, discard or apply again while confirming', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    for (const r of [await b.apply.stage([guestOff]), await b.apply.discard(), await b.apply.apply()]) {
      expect(r.ok).toBe(false);
      expect(!r.ok && r.error.kind).toBe('conflict');
    }
  });

  it('apply, keep and revert need something to act on', async () => {
    for (const r of [await b.apply.apply(), await b.apply.keep(), await b.apply.revert()])
      expect(!r.ok && r.error.kind).toBe('invalid');
  });

  it('discard drops staged changes', async () => {
    unwrap(await b.apply.stage([channel44]));
    expect(unwrap(await b.apply.discard())).toMatchObject({ state: 'idle', changes: 0 });
    expect(await channel()).toBe('44');
  });

  it('keeps `last` until the next stage', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
    expect(unwrap(await b.apply.status()).last?.outcome).toBe('kept');
    const s = unwrap(await b.apply.stage([guestOff]));
    expect(s.last).toBeUndefined();
  });

  it('a reboot while confirming rolls back', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    unwrap(await b.system.reboot());
    expect((await b.apply.status()).ok).toBe(false);
    sec(61);
    unwrap(await b.session.login('root', 'demo'));
    expect(unwrap(await b.apply.status()).last).toMatchObject({ outcome: 'rolled-back', reason: 'reboot' });
    expect(await channel()).toBe('44');
  });
});
