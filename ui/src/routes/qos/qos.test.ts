// QoS / SQM (#60): sqm queue ↔ form, ops for safe apply, before/after bufferbloat, and the page on the
// mock backend staging a queue change.
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { unwrap, type UciConfig } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { beforeAfter, formOf, linkOf, opsFor, queueFor, validate } from './model';

const cfg: UciConfig = {
  wan: {
    '.type': 'queue',
    '.name': 'wan',
    enabled: '1',
    interface: 'wan',
    download: '900000',
    upload: '300000',
    qdisc: 'cake',
    script: 'piece_of_cake.qos',
    linklayer: 'ethernet',
    overhead: '44',
  },
} as never;
const line = { iface: 'wan', device: 'wan', primary: true };

describe('qos model', () => {
  it('reads the queue as the board shows it', () => {
    expect(formOf(cfg.wan)).toEqual({
      enabled: true,
      down: '900',
      up: '300',
      qdisc: 'cake',
      link: 'ethernet',
    });
    expect(linkOf({ linklayer: 'ethernet', overhead: '34' } as never)).toBe('vdsl');
    expect(linkOf({ linklayer: 'atm' } as never)).toBe('atm');
    expect(linkOf(undefined)).toBe('none');
  });

  it('stages only what changed, and adds a queue for a line without one', () => {
    const q = queueFor(cfg, line);
    expect(opsFor(q, q.form, cfg)).toEqual([]);
    expect(opsFor(q, { ...q.form, down: '850', link: 'vdsl' }, cfg)).toEqual([
      { op: 'set', config: 'sqm', section: 'wan', values: { download: '850000', overhead: '34' } },
    ]);
    expect(opsFor(q, { ...q.form, link: 'none' }, cfg)).toEqual([
      { op: 'set', config: 'sqm', section: 'wan', values: { linklayer: 'none' } },
      { op: 'delete', config: 'sqm', section: 'wan', options: ['overhead'] },
    ]);
    const fresh = queueFor({}, { iface: 'wan', device: 'eth1', primary: true }, {
      down_bps: 500e6,
      up_bps: 50e6,
    } as never);
    expect(fresh.form).toMatchObject({ enabled: false, down: '475', up: '48' });
    expect(opsFor(fresh, fresh.form, {})).toEqual([]);
    const ops = opsFor(fresh, { ...fresh.form, enabled: true }, {});
    expect(ops[0]).toMatchObject({ op: 'add', config: 'sqm', type: 'queue', name: 'orbo_eth1' });
  });

  it('validates speeds', () => {
    expect(validate({ enabled: true, down: '', up: 'x', qdisc: 'cake', link: 'ethernet' })).toEqual({
      down: 'required',
      up: 'bad-value',
    });
    expect(validate({ enabled: false, down: '', up: '', qdisc: 'cake', link: 'ethernet' })).toEqual({});
  });

  it('pairs the latest test with and without the smart queue', async () => {
    resetDemo();
    unwrap(await backend.session.login('root', 'demo'));
    const h = unwrap(await backend.speedtest.history({ limit: 10 }));
    const ba = beforeAfter(h, 'wan');
    expect([ba.with?.grade, ba.without?.grade]).toEqual(['A', 'C']);
  });
});

describe('QoS page', () => {
  beforeEach(async () => {
    resetDemo();
    await backend.session.login('root', 'demo');
    await apply.refresh();
  });
  afterEach(() => {
    cleanup();
    document.body.innerHTML = '';
  });

  it('shows the board and stages a new download speed', async () => {
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByRole('heading', { name: /Smart queue is on/ })).toBeTruthy();
    const down = (await screen.findByLabelText('Download')) as HTMLInputElement;
    expect(down.value).toBe('900');
    await fireEvent.input(down, { target: { value: '850' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Save' }));
    await waitFor(async () => {
      const d = unwrap(await backend.apply.diff());
      expect(d.some((c) => c.config === 'sqm' && c.option === 'download' && c.value === '850000')).toBe(true);
    });
  });
});
