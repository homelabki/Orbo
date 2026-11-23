import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import type { WizardLan } from '$api';
import { ok } from '../../../api/errors';
import { backend, resetDemo } from '../../../mock/backend';
import { resetDraft } from '../draft.svelte';
import Lan from '../steps/Lan.svelte';
import { issueMessage, lanErrors, poolSize } from './check';
import { hostRange, intToIp, moveRange, netmask, overlaps } from './ip';

const base = (): WizardLan => ({
  address: '192.168.1.1',
  mask: 24,
  dhcp: { start: '192.168.1.100', end: '192.168.1.250', leasetime: 12 },
  domain: 'home.lan',
  dns: { mode: 'encrypted' },
});

describe('ip', () => {
  it('does subnet math', () => {
    expect(netmask(24)).toBe('255.255.255.0');
    expect(netmask(22)).toBe('255.255.252.0');
    const r = hostRange({ address: '10.0.5.1', mask: 22 });
    expect([intToIp(r.min), intToIp(r.max)]).toEqual(['10.0.4.1', '10.0.7.254']);
    expect(overlaps({ address: '192.168.1.1', mask: 23 }, { address: '192.168.0.9', mask: 24 })).toBe(true);
    expect(overlaps({ address: '192.168.1.1', mask: 24 }, { address: '192.168.0.9', mask: 24 })).toBe(false);
  });

  it('moves a range to another subnet, skipping the router', () => {
    const from = { address: '192.168.1.1', mask: 24 };
    expect(
      moveRange({ start: '192.168.1.100', end: '192.168.1.250' }, from, { address: '10.0.0.1', mask: 24 }),
    ).toEqual({ start: '10.0.0.100', end: '10.0.0.250' });
    expect(
      moveRange({ start: '192.168.1.100', end: '192.168.1.250' }, from, {
        address: '192.168.1.120',
        mask: 24,
      }),
    ).toEqual({ start: '192.168.1.121', end: '192.168.1.250' });
    expect(moveRange({ start: 'x', end: 'y' }, from, { address: '10.1.1.1', mask: 30 })).toEqual({
      start: '10.1.1.2',
      end: '10.1.1.2',
    });
  });
});

describe('lanErrors', () => {
  it('accepts the defaults and counts the pool', () => {
    expect(lanErrors(base())).toEqual({});
    expect(poolSize(base())).toBe(151);
  });

  it('checks the range against the subnet and the router address', () => {
    expect(lanErrors({ ...base(), address: '10.0.0.1' })).toEqual({
      'lan.dhcp.start': { code: 'outside-subnet', params: { min: '10.0.0.1', max: '10.0.0.254' } },
      'lan.dhcp.end': { code: 'outside-subnet', params: { min: '10.0.0.1', max: '10.0.0.254' } },
    });
    expect(lanErrors({ ...base(), address: '192.168.1.150' })['lan.dhcp.start']).toEqual({
      code: 'overlap',
      params: { address: '192.168.1.150' },
    });
    const v = base();
    v.dhcp.end = '192.168.1.50';
    expect(lanErrors(v)['lan.dhcp.end']?.code).toBe('out-of-range');
    expect(lanErrors({ ...base(), address: '192.168.1.255' })['lan.address']?.code).toBe('not-host');
    expect(lanErrors({ ...base(), address: '192.168.1' })['lan.address']?.code).toBe('bad-value');
  });

  it('refuses overlapping guest, smart-home and uplink subnets', () => {
    const v = {
      ...base(),
      guest: { address: '192.168.1.200', mask: 24 },
      iot: { address: '192.168.40.1', mask: 24 },
    };
    expect(lanErrors(v)['lan.guest.address']?.code).toBe('overlap');
    v.guest = { address: '192.168.40.1', mask: 24 };
    expect(lanErrors(v)['lan.iot.address']?.code).toBe('overlap');
    const wan = [{ name: 'Fiber', subnet: { address: '192.168.1.254', mask: 24 } }];
    expect(lanErrors(base(), wan)['lan.address']).toEqual({ code: 'overlap-wan', params: { name: 'Fiber' } });
  });

  it('checks lease time, domain and custom servers', () => {
    const v = base();
    v.dhcp.leasetime = 200;
    v.domain = 'home..lan';
    v.dns = { mode: 'custom', servers: ['9.9.9.9', '1.1.1'] };
    expect(Object.keys(lanErrors(v))).toEqual(['lan.dhcp.leasetime', 'lan.domain', 'lan.dns.servers.1']);
    v.dns = { mode: 'custom', servers: [] };
    expect(lanErrors(v)['lan.dns.servers.0']?.code).toBe('required');
  });

  it('words messages by field, then by code', () => {
    expect(issueMessage('lan.dhcp.leasetime', { code: 'out-of-range' })).toBe(
      'Type a number of hours from 1 to 168 (one week).',
    );
    expect(
      issueMessage('lan.dns.mode', { code: 'not-found', params: { package: 'https-dns-proxy' } }),
    ).toContain('needs the https-dns-proxy package');
    expect(issueMessage('lan.whatever', { code: 'nope' })).toBe('The router did not accept this value.');
  });
});

describe('LAN step', () => {
  let draft: WizardLan | undefined;
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;

  function mount(start?: WizardLan) {
    draft = start;
    render(Lan, {
      draft: start,
      mode: 'router',
      onChange: (v: WizardLan) => (draft = v),
      onValid: (v: boolean) => (valid = v),
      setMode: () => {},
      goTo: () => {},
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
    });
  }
  const field = (label: string) => screen.getByLabelText(label) as HTMLInputElement;
  const type = async (label: string, v: string) => {
    await fireEvent.input(field(label), { target: { value: v } });
    await fireEvent.focusOut(field(label));
  };

  beforeEach(async () => {
    resetDemo();
    sessionStorage.clear();
    resetDraft();
    valid = false;
    next = null;
    await backend.session.login('root', 'demo');
  });
  afterEach(async () => {
    cleanup();
    vi.restoreAllMocks();
    await backend.session.logout();
  });

  it('starts from the router’s values', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(field('Router address').value).toBe('192.168.1.1');
    expect(field('Local domain').value).toBe('home.lan');
    expect(screen.getByText('No reconnect needed.')).toBeTruthy();
    expect(screen.getByText('151 addresses')).toBeTruthy();
    expect(screen.getByRole('radio', { name: /Orbo’s encrypted DNS/ }).getAttribute('aria-checked')).toBe(
      'true',
    );
    expect(screen.getByRole('radio', { name: /Uses the servers Fiber sends/ })).toBeTruthy();
    expect(field('Guest network address').value).toBe('192.168.40.1');
    expect(draft).toMatchObject({
      address: '192.168.1.1',
      mask: 24,
      domain: 'home.lan',
      dns: { mode: 'encrypted' },
    });
  });

  it('warns about the reconnect and fixes the range for a new address', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await type('Router address', '10.0.0.1');
    expect(screen.getByText('You will need to reconnect.')).toBeTruthy();
    expect(
      screen.getAllByText('Outside your network. Pick an address from 10.0.0.1 to 10.0.0.254.'),
    ).toHaveLength(2);
    expect(valid).toBe(false);
    await fireEvent.click(screen.getByRole('button', { name: 'Use 10.0.0.100 – 10.0.0.250' }));
    expect(field('First device address').value).toBe('10.0.0.100');
    expect(valid).toBe(true);
    expect(draft?.dhcp).toEqual({ start: '10.0.0.100', end: '10.0.0.250', leasetime: 12 });
  });

  it('refuses a subnet that overlaps an uplink', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await type('Router address', '84.12.53.10');
    expect(screen.getByText(/overlaps the network of Fiber, your internet connection/)).toBeTruthy();
    expect(valid).toBe(false);
  });

  it('picks the DNS from the keyboard and needs a custom server', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const enc = screen.getByRole('radio', { name: /encrypted DNS/ });
    await fireEvent.keyDown(enc, { key: 'ArrowDown' });
    expect(draft?.dns).toEqual({ mode: 'provider' });
    await fireEvent.keyDown(screen.getByRole('radio', { name: /Your provider’s DNS/ }), { key: 'ArrowDown' });
    expect(draft?.dns).toEqual({ mode: 'custom', servers: [] });
    await waitFor(() => expect(document.activeElement?.getAttribute('aria-checked')).toBe('true'));
    expect(valid).toBe(false);
    expect(field('First server').disabled).toBe(false);
    await type('First server', '9.9.9.9');
    await type('Second server', '1.1.1.1');
    expect(draft?.dns).toEqual({ mode: 'custom', servers: ['9.9.9.9', '1.1.1.1'] });
    expect(valid).toBe(true);
  });

  it('resumes from the draft', async () => {
    mount({
      ...base(),
      address: '192.168.8.1',
      dhcp: { start: '192.168.8.10', end: '192.168.8.20', leasetime: 4 },
    });
    await waitFor(() => expect(valid).toBe(true));
    expect(field('Router address').value).toBe('192.168.8.1');
    expect(field('Lease time').value).toBe('4');
    expect(screen.getByText('11 addresses')).toBeTruthy();
  });

  it('shows the router’s refusal of encrypted DNS and stays', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const validate = vi.spyOn(backend.wizard, 'validate').mockResolvedValue(
      ok({
        valid: false,
        errors: [
          { step: 'lan', field: 'lan.dns.mode', code: 'not-found', params: { package: 'https-dns-proxy' } },
          { step: 'wifi', field: 'wifi.country', code: 'bad-value' },
        ],
        warnings: [],
        changes: [],
      }),
    );
    expect(await next!()).toBe(false);
    expect(validate).toHaveBeenCalledOnce();
    expect(validate.mock.calls[0]![0].lan?.address).toBe('192.168.1.1');
    expect(screen.getByRole('alert').textContent).toContain('needs the https-dns-proxy package');
    expect(document.activeElement?.id).toMatch(/dns-encrypted$/);

    await fireEvent.click(screen.getByRole('radio', { name: /Your provider’s DNS/ }));
    expect(screen.queryByRole('alert')).toBeNull();
    validate.mockResolvedValue(ok({ valid: true, errors: [], warnings: [], changes: [] }));
    expect(await next!()).toBe(true);
  });

  it('passes the real mock validation', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(await next!()).toBe(true);
  });
});
