import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap, type TrafficSeries } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { uciText } from '$lib/uci-text';
import { backend, resetDemo } from '../../mock/backend';
import { ordinal, parseMac, pendingParts, sparseLabels, usageDays, weekBlocks, when } from './detail';
import Page from './Page.svelte';

const IPAD = '3C:22:FB:90:11:AE';
const NAS = '00:11:32:8E:4F:02';
const ORBO_AP = '94:83:C4:3E:01:7F';
const UBNT_AP = '78:8A:20:5A:71:E3';

beforeEach(async () => {
  resetDemo();
  sessionStorage.clear();
  await backend.session.login('root', 'demo');
  await apply.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const staged = async () => unwrap(await backend.apply.diff());
const open = (mac: string) => render(Page, { params: [mac], query: new URLSearchParams() });

describe('detail helpers', () => {
  it('parse any MAC spelling from the route', () => {
    expect(parseMac('3c-22-fb-90-11-ae')).toBe(IPAD);
    expect(parseMac('3C%3A22%3AFB%3A90%3A11%3AAE')).toBe(IPAD);
    expect(parseMac('nope')).toBeNull();
  });

  it('turn schedules into week blocks, wrapping overnight windows', () => {
    const b = weekBlocks({
      schedules: [
        {
          id: 'a',
          group: 'g',
          name: 'Nights',
          enabled: true,
          days: ['sun', 'sat'],
          start: '21:00',
          stop: '07:00',
        },
        { id: 'b', group: 'g', name: 'Off', enabled: false, days: ['mon'], start: '10:00', stop: '11:00' },
        { id: 'c', group: 'g', name: 'Lunch', enabled: true, days: ['wed'], start: '12:00', stop: '13:30' },
      ],
    });
    expect(b.sun).toEqual([
      [0, 7],
      [21, 24],
    ]);
    expect(b.mon).toEqual([[0, 7]]);
    expect(b.wed).toEqual([[12, 13.5]]);
    expect(b.tue).toEqual([]);
  });

  it('cut the 30-day series to 7 days and find the busiest full day', () => {
    const s: TrafficSeries = {
      scope: 'client',
      range: '30d',
      step: 86400,
      start: Date.UTC(2026, 9, 24) / 1000,
      down: Array.from({ length: 30 }, (_, i) => (i === 25 ? 9e9 : 1e9)),
      up: Array.from({ length: 30 }, () => 1e8),
    };
    const u = usageDays(s, 7);
    expect(u.down).toHaveLength(7);
    expect(u.labels.at(-1)).toBe('Today');
    expect(u.totalDown).toBe(15e9);
    expect(u.busiest).toBeTruthy();
    expect(sparseLabels(usageDays(s, 30).labels)).toHaveLength(7);
  });

  it('find staged changes for this device', () => {
    const c = { mac: IPAD, sections: { host: 'kids_ipad' } };
    expect(pendingParts([{ config: 'dhcp', op: 'set', section: 'kids_ipad', option: 'ip' }], c)).toEqual({
      fixed: true,
      block: false,
      limit: false,
    });
    expect(
      pendingParts([{ config: 'firewall', op: 'add', section: 'orbo_block_3c22fb9011ae' }], c).block,
    ).toBe(true);
    expect(pendingParts(null, c).limit).toBe(false);
  });

  it('format times, ordinals and UCI text', () => {
    const now = Date.UTC(2026, 10, 22, 12) / 1000;
    expect(when(now - 86400, now)).toBe('Yesterday');
    expect([1, 2, 3, 4, 11, 22].map(ordinal)).toEqual(['1st', '2nd', '3rd', '4th', '11th', '22nd']);
    expect(
      uciText([
        { '.type': 'host', '.name': 'kids_ipad', '.anonymous': false, mac: IPAD, ip: '192.168.1.57' },
      ]),
    ).toBe(`config host 'kids_ipad'\n\toption mac '${IPAD}'\n\toption ip '192.168.1.57'`);
  });
});

describe('Client detail screen', () => {
  it('shows the device, its group schedule and Wake-on-LAN disabled on Wi-Fi', async () => {
    open(IPAD);
    expect(await screen.findByRole('textbox', { name: 'Device name' })).toHaveProperty('value', 'Kids iPad');
    expect(screen.getByText(IPAD)).toBeTruthy();
    expect(await screen.findByText(/Member of group Kids with Kids laptop/)).toBeTruthy();
    const wake = screen.getByRole('button', { name: 'Wake this device' }) as HTMLButtonElement;
    expect(wake.disabled).toBe(true);
    expect(screen.getByText('Only wired devices that support it. Kids iPad is on Wi-Fi.')).toBeTruthy();
  });

  it('wakes a wired device', async () => {
    open(NAS);
    const wake = (await screen.findByRole('button', { name: 'Wake this device' })) as HTMLButtonElement;
    expect(wake.disabled).toBe(false);
  });

  it('stages a new fixed IP into safe apply and marks it as not applied yet', async () => {
    open(IPAD);
    const card = (await screen.findByRole('heading', { name: 'Fixed IP' })).closest('section')!;
    const ip = within(card).getByLabelText('IP address');
    await fireEvent.input(ip, { target: { value: '192.168.1.59' } });
    await fireEvent.click(within(card).getByRole('button', { name: 'Save' }));
    await waitFor(async () => expect((await staged()).length).toBeGreaterThan(0));
    const changes = await staged();
    expect(changes.every((c) => c.label === 'Fixed IP 192.168.1.59 for Kids iPad')).toBe(true);
    expect(await within(card).findByText('Not applied yet')).toBeTruthy();
  });

  it('shows the router field error for a taken address', async () => {
    open(IPAD);
    const card = (await screen.findByRole('heading', { name: 'Fixed IP' })).closest('section')!;
    await fireEvent.input(within(card).getByLabelText('IP address'), { target: { value: '192.168.1.42' } });
    await fireEvent.click(within(card).getByRole('button', { name: 'Save' }));
    expect(await within(card).findByText(/Another device/)).toBeTruthy();
    expect(await staged()).toEqual([]);
  });

  it('stages a block and a speed limit', async () => {
    open(IPAD);
    await fireEvent.click(await screen.findByRole('button', { name: 'Block this device' }));
    await waitFor(async () => expect((await staged()).some((c) => c.label === 'Block Kids iPad')).toBe(true));

    const card = screen.getByRole('heading', { name: 'Bandwidth limit' }).closest('section')!;
    await fireEvent.click(within(card).getByRole('switch'));
    await fireEvent.input(within(card).getByLabelText('Download'), { target: { value: '20' } });
    await fireEvent.input(within(card).getByLabelText('Upload'), { target: { value: '5' } });
    await fireEvent.click(within(card).getByRole('button', { name: 'Save' }));
    await waitFor(async () =>
      expect(
        (await staged()).some((c) => c.label === 'Speed limit for Kids iPad: 20 Mbps down, 5 Mbps up'),
      ).toBe(true),
    );
  });

  it('renames at once, without safe apply', async () => {
    open(IPAD);
    const field = await screen.findByRole('textbox', { name: 'Device name' });
    await fireEvent.input(field, { target: { value: 'Tablet' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Rename' }));
    await waitFor(async () => expect(unwrap(await backend.clients.get(IPAD)).name).toBe('Tablet'));
    expect(await staged()).toEqual([]);
  });

  // access points (#346)
  it('shows the access point card of an Orbo AP, with its interface and the fixed-address hint', async () => {
    open(ORBO_AP);
    const card = (await screen.findByRole('heading', { name: 'Access point' })).closest('section')!;
    expect(within(card).getByText('Orbo access point')).toBeTruthy();
    expect(within(card).getByText(/Wired link/)).toBeTruthy();
    const link = within(card).getByRole('link', { name: /Open its interface/ });
    expect(link.getAttribute('href')).toBe('http://192.168.1.70:8888/');
    expect(within(card).getByText(/No fixed address yet/)).toBeTruthy();
    await fireEvent.click(within(card).getByRole('button', { name: 'Give it a fixed IP' }));
    const fixed = screen.getByRole('heading', { name: 'Fixed IP' }).closest('section')!;
    expect((within(fixed).getByRole('switch') as HTMLInputElement).checked).toBe(true);
    expect(within(fixed).getByLabelText('IP address')).toHaveProperty('value', '192.168.1.70');
  });

  it('opens a vendor access point on port 80 and lets the user unmark a wrong guess', async () => {
    open(UBNT_AP);
    const card = (await screen.findByRole('heading', { name: 'Access point' })).closest('section')!;
    expect(within(card).getByText('Ubiquiti access point')).toBeTruthy();
    expect(
      within(card)
        .getByRole('link', { name: /Open its interface/ })
        .getAttribute('href'),
    ).toBe('http://192.168.1.81/');
    await fireEvent.click(within(card).getByRole('switch', { name: /This device is an access point/ }));
    await waitFor(async () => expect(unwrap(await backend.clients.get(UBNT_AP)).ap_mark).toBe(false));
    await waitFor(() => expect(screen.queryByRole('heading', { name: 'Access point' })).toBeNull());
    expect(unwrap(await backend.clients.get(UBNT_AP)).ap).toBeUndefined();
  });

  it('marks any device as an access point', async () => {
    open(IPAD);
    await fireEvent.click(await screen.findByRole('switch', { name: /This device is an access point/ }));
    expect(await screen.findByText('Apple access point')).toBeTruthy();
    expect(unwrap(await backend.clients.get(IPAD)).ap).toEqual({ kind: 'user' });
    expect(await staged()).toEqual([]);
  });

  it('says when the device is unknown', async () => {
    open('02:00:00:00:00:01');
    expect(await screen.findByText('Device not found')).toBeTruthy();
  });
});
