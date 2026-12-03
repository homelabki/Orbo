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
  describe('idempotent staging (#245)', () => {
    const ch = (v: string): ChangeOp => ({
      op: 'set',
      config: 'wireless',
      section: 'radio1',
      values: { channel: v },
    });

    it('on → off → on leaves one change; back to the committed value leaves none', async () => {
      expect(unwrap(await b.apply.stage([ch('36')], 'Channel')).changes).toBe(1);
      expect(unwrap(await b.apply.stage([ch('44')], 'Channel'))).toMatchObject({ state: 'idle', changes: 0 });
      for (const v of ['36', '44', '36', '100']) unwrap(await b.apply.stage([ch(v)], 'Channel'));
      expect(unwrap(await b.apply.status()).changes).toBe(1);
      expect(unwrap(await b.apply.diff())).toEqual([
        {
          config: 'wireless',
          op: 'set',
          section: 'radio1',
          option: 'channel',
          value: '100',
          label: 'Channel',
        },
      ]);
    });

    it('keeps the other options of an earlier change set', async () => {
      unwrap(
        await b.apply.stage([
          { op: 'set', config: 'wireless', section: 'radio1', values: { channel: '36', txpower: '20' } },
        ]),
      );
      unwrap(await b.apply.stage([ch('44')]));
      expect(unwrap(await b.apply.diff()).map((c) => [c.option, c.value])).toEqual([['txpower', '20']]);
    });

    it('a list back to its committed value, a deleted option set again', async () => {
      unwrap(
        await b.apply.stage([{ op: 'delete', config: 'wireless', section: 'radio1', options: ['htmode'] }]),
      );
      expect(unwrap(await b.apply.status()).changes).toBe(1);
      unwrap(
        await b.apply.stage([
          { op: 'set', config: 'wireless', section: 'radio1', values: { htmode: 'HE80' } },
        ]),
      );
      expect(unwrap(await b.apply.status()).changes).toBe(0);
    });

    it('a section added then deleted cancels out', async () => {
      unwrap(
        await b.apply.stage([
          { op: 'add', config: 'dhcp', type: 'host', name: 'tv', values: { ip: '192.168.1.50' } },
        ]),
      );
      unwrap(
        await b.apply.stage([{ op: 'set', config: 'dhcp', section: 'tv', values: { ip: '192.168.1.51' } }]),
      );
      expect(unwrap(await b.apply.status()).changes).toBe(2);
      expect(unwrap(await b.apply.stage([{ op: 'delete', config: 'dhcp', section: 'tv' }]))).toMatchObject({
        state: 'idle',
        changes: 0,
      });
    });
  });

  it('starts idle with no checks', async () => {
    expect(unwrap(await b.apply.status())).toEqual({ state: 'idle', changes: 0, checks: [] });
  });

  it('stage → diff → apply → checks pending 5 s, then ok → keep', async () => {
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
      'wan:pending',
      'lan:pending',
      'ui:pending',
      'dns:pending',
    ]);
    expect(mid.seconds_left).toBe(59);

    sec(3.4);
    const done = unwrap(await b.apply.status());
    expect(done.checks.every((c) => c.status === 'ok')).toBe(true);
    expect(done.seconds_left).toBe(55);

    const kept = unwrap(await b.apply.keep());
    expect(kept).toMatchObject({ state: 'idle', changes: 0, last: { outcome: 'kept', changes: 2 } });
    expect(await channel()).toBe('36');
    expect(await runningChannel()).toBe('36');
    expect(unwrap(await b.apply.diff())).toEqual([]);

    // Kept for good: no rollback later.
    sec(120);
    expect(await channel()).toBe('36');
  });

  it('rolls back by itself at 0 with reason "timeout"; the changes are staged again', async () => {
    unwrap(await b.apply.stage([channel44], '5 GHz channel'));
    const t0 = b.demo.now();
    unwrap(await b.apply.apply());
    sec(59);
    expect(unwrap(await b.apply.status())).toMatchObject({ state: 'confirming', seconds_left: 1 });
    expect(await channel()).toBe('36');

    sec(1);
    const s = unwrap(await b.apply.status());
    expect(s).toEqual({
      state: 'staged',
      changes: 1,
      checks: [],
      last: { outcome: 'rolled-back', reason: 'timeout', changes: 1, at: Math.floor((t0 + 60_000) / 1000) },
    });
    expect(await runningChannel()).toBe('44');
    expect(await channel()).toBe('36');
    expect(unwrap(await b.apply.diff())).toEqual([
      expect.objectContaining({ section: 'radio1', option: 'channel', value: '36', label: '5 GHz channel' }),
    ]);
  });

  it('rolls back even if nobody polls during the countdown', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply(30));
    sec(600);
    expect(await runningChannel()).toBe('44');
    expect(unwrap(await b.apply.status()).last).toMatchObject({ outcome: 'rolled-back', reason: 'timeout' });
  });

  it('honours a custom timeout and rejects one out of range', async () => {
    unwrap(await b.apply.stage([channel44]));
    const bad = await b.apply.apply(10);
    expect(!bad.ok && bad.error).toMatchObject({ kind: 'invalid', fields: { timeout: 'out-of-range' } });
    expect(unwrap(await b.apply.apply(120))).toMatchObject({ timeout: 120, seconds_left: 120 });
  });

  it('revert restores the previous config and stages the changes again', async () => {
    unwrap(await b.apply.stage([channel44], '5 GHz channel'));
    unwrap(await b.apply.apply());
    sec(5);
    expect(unwrap(await b.apply.revert())).toMatchObject({
      state: 'staged',
      changes: 1,
      last: { outcome: 'reverted', changes: 1 },
    });
    expect(await runningChannel()).toBe('44');
    expect(unwrap(await b.apply.diff())[0]?.label).toBe('5 GHz channel');
  });

  it('try again after a revert, then keep', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.revert());
    expect(unwrap(await b.apply.apply())).toMatchObject({ state: 'confirming', changes: 1 });
    expect(unwrap(await b.apply.keep())).toMatchObject({
      state: 'idle',
      changes: 0,
      last: { outcome: 'kept' },
    });
    expect(await runningChannel()).toBe('36');
  });

  it('a failed health check stays pending for its grace period, then rolls back with "check:<id>"', async () => {
    b.demo.failNextApply('ui');
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    sec(10);
    const waiting = unwrap(await b.apply.status());
    expect(waiting.state).toBe('confirming');
    expect(waiting.checks).toEqual([
      { id: 'wan', status: 'ok' },
      { id: 'lan', status: 'ok' },
      { id: 'ui', status: 'pending', detail: 'not-listening' },
      { id: 'dns', status: 'ok' },
    ]);
    sec(5);
    const s = unwrap(await b.apply.status());
    expect(s.state).toBe('rolling-back');
    expect(s.checks).toEqual([
      { id: 'wan', status: 'ok' },
      { id: 'lan', status: 'ok' },
      { id: 'ui', status: 'fail', detail: 'not-listening' },
      { id: 'dns', status: 'ok' },
    ]);
    const keep = await b.apply.keep();
    expect(!keep.ok && keep.error.kind).toBe('conflict');
    sec(3);
    expect(unwrap(await b.apply.status())).toMatchObject({
      state: 'staged',
      changes: 1,
      last: { outcome: 'rolled-back', reason: 'check:ui' },
    });
    expect(await runningChannel()).toBe('44');
  });

  it('the WAN check has a 30 s grace period, capped at timeout − 5', async () => {
    b.demo.failNextApply('wan');
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    sec(29);
    expect(unwrap(await b.apply.status()).state).toBe('confirming');
    sec(1);
    expect(unwrap(await b.apply.status()).state).toBe('rolling-back');
    sec(3);
    unwrap(await b.apply.discard());

    b.demo.failNextApply('wan');
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply(30));
    sec(25);
    expect(unwrap(await b.apply.status()).checks[0]).toEqual({
      id: 'wan',
      status: 'fail',
      detail: 'no-default-route',
    });
  });

  it('a check that was down before apply is skipped and never fails', async () => {
    b.demo.downBeforeApply('wan');
    b.demo.failNextApply('wan');
    unwrap(await b.apply.stage([channel44]));
    const s = unwrap(await b.apply.apply());
    expect(s.checks[0]).toEqual({ id: 'wan', status: 'skipped', detail: 'down-before' });
    sec(40);
    expect(unwrap(await b.apply.status())).toMatchObject({ state: 'confirming', seconds_left: 20 });
  });

  it('an apply from another session blocks ours, and only that session can keep it', async () => {
    unwrap(await b.apply.stage([channel44]));
    expect(b.demo.applyFromOtherSession(3)).toBe(true);
    expect(unwrap(await b.apply.status())).toMatchObject({
      state: 'confirming',
      changes: 3,
      seconds_left: 60,
    });
    // Our staged change is not running.
    expect(await runningChannel()).toBe('44');
    for (const r of [
      await b.apply.apply(),
      await b.apply.keep(),
      await b.apply.revert(),
      await b.apply.discard(),
    ])
      expect(!r.ok && r.error.kind).toBe('conflict');
    sec(60);
    expect(unwrap(await b.apply.status())).toMatchObject({
      state: 'staged',
      changes: 1,
      last: { outcome: 'rolled-back', reason: 'timeout', changes: 3 },
    });
    expect(b.demo.applyFromOtherSession()).toBe(true);
    expect(b.demo.applyFromOtherSession()).toBe(false);
  });

  it('refuses to stage, discard or apply again while confirming', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    for (const r of [await b.apply.stage([guestOff]), await b.apply.discard(), await b.apply.apply()]) {
      expect(r.ok).toBe(false);
      expect(!r.ok && r.error.kind).toBe('conflict');
    }
  });

  it('apply needs staged changes; keep and revert need an apply waiting', async () => {
    const r = await b.apply.apply();
    expect(!r.ok && r.error).toMatchObject({ kind: 'invalid', fields: { changes: 'none' } });
    for (const r of [await b.apply.keep(), await b.apply.revert()])
      expect(!r.ok && r.error.kind).toBe('conflict');
  });

  it('discard drops staged changes', async () => {
    unwrap(await b.apply.stage([channel44]));
    expect(unwrap(await b.apply.discard())).toMatchObject({ state: 'idle', changes: 0 });
    expect(await channel()).toBe('44');
  });

  it('keeps `last` until the next change set ends, like the router', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
    expect(unwrap(await b.apply.status()).last?.outcome).toBe('kept');
    const s = unwrap(await b.apply.stage([guestOff]));
    expect(s.last?.outcome).toBe('kept');
    unwrap(await b.apply.apply());
    expect(unwrap(await b.apply.revert()).last?.outcome).toBe('reverted');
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

describe('reconnect token (#237)', () => {
  const refused = { kind: 'permission-denied', fields: { token: 'invalid' } };

  it('is issued only while confirming, keeps once without a session', async () => {
    expect((await b.apply.reconnectToken()).ok).toBe(false);
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    const { token, expires_in } = unwrap(await b.apply.reconnectToken());
    expect(token).toMatch(/^[0-9a-f]{32}$/);
    expect(expires_in).toBe(60);
    unwrap(await b.session.logout());

    const r = await b.apply.reconnect('f'.repeat(32), 'keep');
    expect(r.ok ? null : r.error).toMatchObject(refused);
    expect(unwrap(await b.apply.reconnect(token, 'keep'))).toMatchObject({
      state: 'idle',
      last: { outcome: 'kept' },
    });
    const again = await b.apply.reconnect(token, 'keep');
    expect(again.ok ? null : again.error).toMatchObject(refused);
  });

  it('reverts, and expires with the countdown', async () => {
    unwrap(await b.apply.stage([channel44]));
    unwrap(await b.apply.apply());
    const first = unwrap(await b.apply.reconnectToken()).token;
    expect(unwrap(await b.apply.reconnect(first, 'revert'))).toMatchObject({ last: { outcome: 'reverted' } });

    unwrap(await b.apply.apply());
    const second = unwrap(await b.apply.reconnectToken()).token;
    expect((await b.apply.reconnect(first, 'keep')).ok).toBe(false); // an earlier change set's token
    sec(61);
    expect((await b.apply.reconnect(second, 'keep')).ok).toBe(false);
  });
});
