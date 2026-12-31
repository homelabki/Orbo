// Change history (#399): entries in plain words, the demo's orbo.history (record, undo, refusals) and the screen.
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { unwrap, type ChangeOp, type HistoryChange } from '$api';
import { setAcl } from '$lib/access.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { line, uci, whyNot } from './history';

const radio: HistoryChange = {
  config: 'wireless',
  change: 'changed',
  section: 'radio1',
  type: 'wifi-device',
};

describe('plain words', () => {
  it('says what changed, from what to what', () => {
    expect(line({ ...radio, option: 'channel', before: '36', after: '44' })).toBe(
      'Wi-Fi · radio1 · channel: 36 → 44',
    );
    expect(line({ ...radio, option: 'disabled', after: '1', change: 'added' })).toBe(
      'Wi-Fi · radio1 · disabled: on (not set before)',
    );
    expect(line({ ...radio, option: 'noscan', before: '1', change: 'removed' })).toBe(
      'Wi-Fi · radio1 · noscan: no longer set (was 1)',
    );
    expect(line({ ...radio, option: 'key', before: '(hidden)', after: '(hidden)' })).toBe(
      'Wi-Fi · radio1 · password: changed',
    );
    expect(line({ ...radio, option: 'key', after: '(hidden)', change: 'added' })).toContain('hidden value');
    expect(
      line({
        config: 'firewall',
        change: 'removed',
        section: 'cfg0a1b2c',
        type: 'rule',
        anonymous: true,
        name: 'Allow-Ping',
      }),
    ).toBe('Removed: Firewall · Allow-Ping');
    expect(line({ config: 'firewall', change: 'moved' })).toBe('Firewall · New order');
    expect(line({ ...radio, config: 'other', option: 'x', before: '1', after: '2' })).toMatch(/^other · /);
  });

  it('gives the UCI detail', () => {
    expect(uci({ ...radio, option: 'channel', before: '36', after: '44' })).toEqual([
      "- wireless.radio1.channel='36'",
      "+ wireless.radio1.channel='44'",
    ]);
    expect(uci({ ...radio, change: 'added', values: { band: '5g', list: ['a', 'b'] } })).toEqual([
      '+ wireless.radio1=wifi-device',
      "+ wireless.radio1.band='5g'",
      "+ wireless.radio1.list='a' 'b'",
    ]);
  });

  it('has a sentence for every refusal', () => {
    const e = { id: 1, time: 0, source: 'orbo' as const };
    for (const reason of ['undone', 'changed', 'hidden', 'gone', 'order', 'too-large'] as const)
      expect(whyNot({ ...e, undo: { possible: false, reason } }, () => null)).not.toMatch(/^history\./);
    expect(whyNot({ ...e, undo: { possible: false, reason: 'changed', by: 2 } }, () => '3 Jan')).toContain(
      '3 Jan',
    );
    expect(whyNot({ ...e, undo: { possible: true } }, () => null)).toBeNull();
  });
});

const channel = (v: string): ChangeOp[] => [
  { op: 'set', config: 'wireless', section: 'radio1', values: { channel: v } },
];
async function change(ops: ChangeOp[], label?: string) {
  unwrap(await backend.apply.stage(ops, label));
  await keep();
}
async function keep() {
  unwrap(await backend.apply.apply());
  unwrap(await backend.apply.keep());
}
const list = async () => unwrap(await backend.history.list()).entries;

beforeEach(async () => {
  resetDemo();
  setAcl(null);
  await backend.session.login('root', 'demo');
});

describe('mock orbo.history', () => {
  it('starts with entries that agree with the demo home and its backups', async () => {
    const l = await list();
    expect(l.map((e) => [e.id, e.source, e.undo.possible, e.undo.reason])).toEqual([
      [3, 'orbo', true, undefined],
      [2, 'outside', false, 'outside'],
      [1, 'orbo', false, 'hidden'],
    ]);
    const ids = unwrap(await backend.backups.status()).backups.map((b) => b.id);
    expect(ids).toContain(l[0]!.backup);
    expect(ids).toContain(l[2]!.backup);
  });

  it('records what is kept, not what is reverted, and undoes it', async () => {
    unwrap(await backend.apply.stage(channel('100'), 'Channel'));
    unwrap(await backend.apply.apply());
    unwrap(await backend.apply.revert());
    expect(await list()).toHaveLength(3);
    unwrap(await backend.apply.discard());

    await change(channel('100'), 'Channel');
    let l = await list();
    expect(l[0]).toMatchObject({
      id: 4,
      user: 'root',
      labels: ['Channel'],
      count: 1,
      undo: { possible: true },
    });
    await change(channel('36'));
    expect((await list())[1]!.undo).toEqual({ possible: false, reason: 'changed', by: 5 });

    unwrap(await backend.history.undo(5, 'Undo'));
    await keep();
    l = await list();
    expect(l[1]!.undo).toEqual({ possible: false, reason: 'undone', by: 6 });
    expect(l[2]!.undo.possible).toBe(true);
  });

  it('refuses with pending changes, an unknown id and a hidden value', async () => {
    unwrap(await backend.apply.stage(channel('100')));
    expect(await backend.history.undo(3)).toMatchObject({
      ok: false,
      error: { fields: { changes: 'pending' } },
    });
    unwrap(await backend.apply.discard());
    expect(await backend.history.undo(99)).toMatchObject({ ok: false, error: { kind: 'not-found' } });
    expect(await backend.history.undo(1)).toMatchObject({ ok: false, error: { fields: { id: 'hidden' } } });
  });

  it('never keeps a password', async () => {
    await change([
      {
        op: 'add',
        config: 'wireless',
        type: 'wifi-iface',
        name: 'x',
        values: { ssid: 'X', key: 'secret-pass-1' },
      },
    ]);
    const l = await list();
    expect(JSON.stringify(l)).not.toContain('secret-pass-1');
    expect(l[0]!.undo.possible).toBe(true);
  });

  it('a read-only account sees it and cannot undo', async () => {
    await backend.session.login('viewer', 'harbor-view-7319');
    expect((await list()).length).toBe(3);
    expect(await backend.history.undo(3)).toMatchObject({ ok: false, error: { kind: 'permission-denied' } });
  });
});

describe('Changes', () => {
  afterEach(() => {
    cleanup();
    document.body.innerHTML = '';
    setAcl(null);
  });

  it('lists the entries and stages an undo', async () => {
    const { default: Changes } = await import('./Changes.svelte');
    render(Changes);
    const items = within(await screen.findByRole('list', { name: 'Changes' }));
    expect(items.getByText('Changed outside Orbo')).toBeTruthy();
    expect(items.getByText(/may be a password/)).toBeTruthy();
    await fireEvent.click(items.getByRole('button', { name: 'Undo Port forwarding' }));
    await waitFor(async () => {
      const diff = unwrap(await backend.apply.diff());
      expect(diff).toMatchObject([{ option: 'dest_port', value: '5000', label: 'Undo: Port forwarding' }]);
    });
  });

  it('shows no Undo to a read-only account', async () => {
    setAcl({ 'access-group': { orbo: ['read'] }, ubus: {} });
    const { default: Changes } = await import('./Changes.svelte');
    render(Changes);
    await screen.findByText('Changed outside Orbo');
    expect(screen.queryByRole('button', { name: /^Undo/ })).toBeNull();
  });
});
