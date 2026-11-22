import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/svelte';
import { flushSync } from 'svelte';
import { unwrap, type ChangeOp, type Result } from '$api';
import { createMockBackend, type MockBackend } from '../../mock/backend';
import { createConnection } from '$lib/states/connection.svelte';
import { createApplyStore, POLL_MS, type ApplyStore } from './apply.svelte';
import ApplyLayer from './ApplyLayer.svelte';
import { describeValue, groupChanges, outcomeText, rawLine, summarize } from './format';

const channel: ChangeOp = { op: 'set', config: 'wireless', section: 'radio1', values: { channel: '36' } };
const width: ChangeOp = { op: 'set', config: 'wireless', section: 'radio1', values: { htmode: 'HE160' } };

function memoryStorage() {
  const map = new Map<string, string>();
  return {
    map,
    getItem: (k: string) => map.get(k) ?? null,
    setItem: (k: string, v: string) => void map.set(k, v),
  };
}

let b: MockBackend;
let store: ApplyStore;
let toasts: { title: string }[];
let stop: () => void;
let storage: ReturnType<typeof memoryStorage>;

/** Let pending promises settle without moving the clock. */
const settle = () => vi.advanceTimersByTimeAsync(0);
/** Move the clock (mock router and timers alike) by `s` seconds, running polls on the way. */
const sec = (s: number) => vi.advanceTimersByTimeAsync(s * 1000);

function makeStore(backend = b) {
  toasts = [];
  return createApplyStore({
    backend,
    connection: null,
    storage,
    toast: (item) => toasts.push(item),
  });
}

beforeEach(async () => {
  vi.useFakeTimers({ now: Date.UTC(2026, 10, 22, 13, 2, 0) });
  storage = memoryStorage();
  b = createMockBackend({ clock: { now: () => Date.now() } });
  unwrap(await b.session.login('root', 'demo'));
  store = makeStore();
  stop = store.start();
  await settle();
});

afterEach(() => {
  stop();
  cleanup();
  document.body.innerHTML = '';
  vi.useRealTimers();
});

describe('apply store', () => {
  it('reads the state on start and does not poll while idle or staged', async () => {
    const status = vi.spyOn(b.apply, 'status');
    expect(store.state).toBe('idle');
    await store.stage([channel], '5 GHz channel');
    await settle();
    expect(store.pending).toBe(1);
    expect(store.changes?.[0]?.label).toBe('5 GHz channel');
    await sec(10);
    expect(status).not.toHaveBeenCalled();
  });

  it('stage → apply polls every second with the router countdown → keep toasts and stops polling', async () => {
    await store.stage([channel], '5 GHz channel');
    await store.stage([width], 'Channel width');
    const status = vi.spyOn(b.apply, 'status');
    await store.apply();
    expect(store.state).toBe('confirming');
    expect(store.secondsLeft).toBe(60);
    expect(store.status?.checks.map((c) => c.status)).toEqual(['pending', 'pending', 'pending', 'pending']);

    await sec(5);
    expect(status).toHaveBeenCalledTimes(5);
    expect(store.secondsLeft).toBe(55);
    expect(store.status?.checks.every((c) => c.status === 'ok')).toBe(true);

    await store.keep();
    expect(store.state).toBe('idle');
    expect(toasts).toEqual([
      expect.objectContaining({ title: 'Changes kept', body: '2 changes are now active.' }),
    ]);
    status.mockClear();
    await sec(5);
    expect(status).not.toHaveBeenCalled();
    expect(store.outcome).toBeNull();
  });

  it('counts down locally between polls and re-syncs with the router', async () => {
    await store.stage([channel]);
    await store.apply();
    // The router stops answering: polls hang, the countdown keeps moving.
    let release: (r: Result<never>) => void = () => {};
    vi.spyOn(b.apply, 'status').mockImplementation(() => new Promise((r) => (release = r)));
    await sec(3.5);
    expect(store.secondsLeft).toBe(57);
    release({ ok: false, error: { kind: 'network', message: 'down' } });
    vi.mocked(b.apply.status).mockRestore();
    await settle();
    await sec(1);
    // Back in sync with the router's clock.
    expect(store.secondsLeft).toBe(unwrap(await b.apply.status()).seconds_left);
  });

  it('revert: the changes come back staged with an outcome offering Try again', async () => {
    await store.stage([channel], '5 GHz channel');
    await store.apply();
    await sec(2);
    await store.revert();
    expect(store.state).toBe('staged');
    expect(store.outcome).toMatchObject({ outcome: 'reverted', restored: true });
    expect(store.pending).toBe(1);

    await store.apply(); // Try again
    expect(store.outcome).toBeNull();
    expect(store.state).toBe('confirming');
  });

  it('a failed check rolls back with reason check:<id>, then Try again works', async () => {
    b.demo.failNextApply('wan');
    await store.stage([channel], '5 GHz channel');
    await store.apply();
    await sec(30);
    expect(store.state).toBe('rolling-back');
    expect(store.status?.checks.find((c) => c.id === 'wan')?.status).toBe('fail');
    await sec(3);
    expect(store.state).toBe('staged');
    expect(store.outcome).toMatchObject({ outcome: 'rolled-back', reason: 'check:wan', restored: true });
    expect(outcomeText(store.outcome!, 60).body).toMatch(/^Internet stopped working/);

    await store.apply();
    await sec(6);
    await store.keep();
    expect(store.state).toBe('idle');
  });

  it('times out: rolled back with reason timeout; polling stops', async () => {
    await store.stage([channel]);
    await store.apply(30);
    await sec(30);
    await settle();
    expect(store.outcome).toMatchObject({ outcome: 'rolled-back', reason: 'timeout' });
    expect(outcomeText(store.outcome!, store.appliedTimeout).body).toContain('within 30 seconds');
    const status = vi.spyOn(b.apply, 'status');
    await sec(5);
    expect(status).not.toHaveBeenCalled();
  });

  it('restores the countdown after a reload, and the outcome until the user acts on it', async () => {
    await store.stage([channel]);
    await store.apply();
    await sec(10);
    stop();

    const again = makeStore();
    stop = again.start();
    await settle();
    expect(again.state).toBe('confirming');
    expect(again.secondsLeft).toBe(50);
    await again.revert();
    stop();

    const third = makeStore();
    stop = third.start();
    await settle();
    expect(third.outcome).toMatchObject({ outcome: 'reverted', restored: true });
    third.dismiss();
    stop();

    const fourth = makeStore();
    stop = fourth.start();
    await settle();
    expect(fourth.outcome).toBeNull();
    expect(fourth.pending).toBe(1);
  });

  it('discard clears the staged changes', async () => {
    await store.stage([channel]);
    await store.discard();
    expect(store.state).toBe('idle');
    expect(store.changes).toEqual([]);
  });

  it('another session holds the apply: our apply conflicts, keep is refused and the banner says so', async () => {
    await store.stage([channel]);
    b.demo.applyFromOtherSession(2);
    await store.apply();
    await settle();
    expect(store.state).toBe('confirming');
    expect(store.foreign).toBe(true);
    // It ends without being ours: no outcome to report, our change is still staged.
    await sec(61);
    expect(store.state).toBe('staged');
    expect(store.outcome).toBeNull();
    expect(store.foreign).toBe(false);
  });

  it('keep from a session that does not own the apply marks it foreign', async () => {
    b.demo.applyFromOtherSession(1);
    await store.refresh();
    await store.keep();
    await settle();
    expect(store.foreign).toBe(true);
    expect(store.error).toBeNull();
  });

  it('polls only while active and stops when stopped', async () => {
    await store.stage([channel]);
    await store.apply();
    stop();
    const status = vi.spyOn(b.apply, 'status');
    await sec(5);
    expect(status).not.toHaveBeenCalled();
    stop = () => {};
    expect(POLL_MS).toBe(1000);
  });
});

describe('format', () => {
  it('groups changes by label, unlabelled last, and summarises them', () => {
    const changes = [
      { config: 'wireless', op: 'set', section: 'radio1', option: 'channel', value: '36', label: 'Channel' },
      { config: 'system', op: 'set', section: 'cfg01', option: 'hostname', value: 'den' },
      { config: 'wireless', op: 'set', section: 'radio1', option: 'htmode', value: 'HE160', label: 'Width' },
      { config: 'wireless', op: 'set', section: 'radio1', option: 'txpower', value: '20', label: 'Channel' },
    ];
    expect(groupChanges(changes).map((g) => [g.label, g.changes.length])).toEqual([
      ['Channel', 2],
      ['Width', 1],
      [null, 1],
    ]);
    expect(summarize(changes)).toBe('Channel, Width, Other changes');
    expect(summarize([...changes, { config: 'x', op: 'set', section: 'y', label: 'More' }])).toBe(
      'Channel, Width and 2 more',
    );
  });

  it('describes values and raw lines', () => {
    expect(describeValue({ config: 'firewall', op: 'remove', section: 'rule3' })).toBe('Removed');
    expect(
      rawLine({ config: 'wireless', op: 'set', section: 'radio1', option: 'channel', value: '36' }),
    ).toBe("wireless.radio1.channel='36'");
    expect(rawLine({ config: 'firewall', op: 'remove', section: 'rule3' })).toBe('-firewall.rule3');
  });
});

describe('ApplyLayer', () => {
  it('pending banner → review dialog → apply → countdown → keep', async () => {
    vi.useRealTimers();
    b = createMockBackend();
    unwrap(await b.session.login('root', 'demo'));
    store = makeStore();
    stop = store.start();
    render(ApplyLayer, { store, connection: createConnection() });
    await store.stage([channel], '5 GHz channel');
    await vi.waitFor(() => expect(screen.getByText('1 pending change:')).toBeTruthy());
    expect(screen.getByText('5 GHz channel')).toBeTruthy();

    await fireEvent.click(screen.getByRole('button', { name: 'Review and apply' }));
    const dialog = await screen.findByRole('dialog', { name: 'Review 1 change' });
    expect(dialog.textContent).toContain('wireless · radio1 · channel');
    await fireEvent.click(screen.getByRole('button', { name: 'Apply with rollback' }));

    const region = await screen.findByRole('region', { name: 'Confirm changes' });
    expect(region.textContent).toContain('Keep them within 60 seconds');
    expect(screen.queryByRole('button', { name: 'Close' })).toBeNull();
    await fireEvent.click(screen.getByRole('button', { name: 'Keep changes' }));
    await vi.waitFor(() => expect(screen.queryByRole('region', { name: 'Confirm changes' })).toBeNull());
    flushSync();
    expect(toasts[0]?.title).toBe('Changes kept');
  });
});
