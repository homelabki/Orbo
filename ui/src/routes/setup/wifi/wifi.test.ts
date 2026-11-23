import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import type { WizardWifi } from '$api';
import { ok } from '../../../api/errors';
import { backend, resetDemo } from '../../../mock/backend';
import { resetDraft } from '../draft.svelte';
import Wifi from '../steps/Wifi.svelte';
import { issueMessage, keyError, ssidError, wifiErrors } from './check';
import { countries } from './countries';
import { WORDS, generatePassword, strength } from './password';
import { encodeQr, qrPath, wifiPayload } from './qr';

describe('qr', () => {
  it('encodes "hi" like the reference (version 1-M, mask 3)', () => {
    // Checked against segno (layout, format bits) and by reading the codewords back (RS-valid).
    const rows = [
      '111111101111101111111',
      '100000101011001000001',
      '101110100011001011101',
      '101110101100101011101',
      '101110100100001011101',
      '100000100010001000001',
      '111111101010101111111',
      '000000001110000000000',
      '101101110110001001011',
      '011101010010100100001',
      '100001111000111110011',
      '001100010010110000010',
      '111010100001010010101',
      '000000001100010100100',
      '111111101100011010100',
      '100000101111111001001',
      '101110100101001001001',
      '101110101000010010010',
      '101110101001010011100',
      '100000100011101011001',
      '111111101101100101000',
    ];
    const q = encodeQr('hi', 3);
    expect(q.modules.map((r) => r.map((c) => (c ? 1 : 0)).join(''))).toEqual(rows);
  });

  it('grows with the payload and draws a path', () => {
    expect(encodeQr(wifiPayload('Orbo-Home', 'sae-mixed', 'maple-harbor-7319')).size).toBe(33);
    expect(encodeQr('x'.repeat(150)).size).toBe(49);
    expect(encodeQr('a'.repeat(600)).size).toBe(93);
    expect(qrPath(encodeQr('hi'))).toMatch(/^M4 4h1v1h-1z/);
  });

  it('builds WIFI: payloads with escaping', () => {
    expect(wifiPayload('Orbo-Home', 'sae-mixed', 'maple-harbor-7319')).toBe(
      'WIFI:T:WPA;S:Orbo-Home;P:maple-harbor-7319;;',
    );
    expect(wifiPayload('a;b', 'sae', 'c:d\\')).toBe('WIFI:T:SAE;S:a\\;b;P:c\\:d\\\\;;');
    expect(wifiPayload('Open', 'none')).toBe('WIFI:T:nopass;S:Open;;');
  });
});

describe('password', () => {
  it('makes typeable passwords from 256 distinct words', () => {
    expect(new Set(WORDS).size).toBe(256);
    for (let i = 0; i < 20; i++) expect(generatePassword()).toMatch(/^[a-z]+-[a-z]+-[a-z]+-\d{4}$/);
    expect(strength('short')).toBe(0);
    expect(strength('maple-harbor-7319')).toBeGreaterThanOrEqual(3);
  });
});

describe('checks', () => {
  it('counts SSID bytes, not characters', () => {
    expect(ssidError('')).toEqual({ code: 'required' });
    expect(ssidError('é'.repeat(16))).toBeUndefined();
    expect(ssidError('é'.repeat(17))).toEqual({ code: 'too-long', params: { bytes: 34 } });
    expect(ssidError('☕'.repeat(11))).toEqual({ code: 'too-long', params: { bytes: 33 } });
  });

  it('wants 8–63 characters or 64 hex digits', () => {
    expect(keyError({ encryption: 'psk2', key: '1234567' })?.code).toBe('too-short');
    expect(keyError({ encryption: 'psk2', key: '12345678' })).toBeUndefined();
    expect(keyError({ encryption: 'psk2', key: 'x'.repeat(64) })?.code).toBe('too-long');
    expect(keyError({ encryption: 'psk2', key: 'a'.repeat(64) })).toBeUndefined();
    expect(keyError({ encryption: 'none' })).toBeUndefined();
  });

  it('skips disabled networks and words messages', () => {
    const w: WizardWifi = {
      country: 'FR',
      networks: [
        { network: 'lan', enabled: true, ssid: 'x', key: 'short', encryption: 'sae', bands: [] },
        { network: 'guest', enabled: false, ssid: '', encryption: 'sae', bands: ['2g'] },
      ],
    };
    expect(Object.keys(wifiErrors(w))).toEqual(['lan.key', 'lan.bands']);
    expect(issueMessage('lan.key', { code: 'too-short', params: { count: 5 } })).toBe(
      'Use at least 8 characters (5 now).',
    );
    expect(issueMessage('lan.band_ssids.5g', { code: 'required' })).toBe('Type a network name.');
  });

  it('names countries', () => {
    const list = countries('XK');
    expect(list.find((c) => c.code === 'FR')?.name).toBe('France');
    expect(list.some((c) => c.code === 'XK')).toBe(true);
  });
});

describe('Wi-Fi step', () => {
  let draft: WizardWifi | undefined;
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;

  function mount(start?: WizardWifi, mode: 'router' | 'meshNode' = 'router') {
    draft = start;
    render(Wifi, {
      draft: start,
      mode,
      onChange: (v: WizardWifi) => (draft = v),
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
  const home = () => draft?.networks.find((n) => n.network === 'lan');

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

  it('starts from the router’s three networks', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(field('Network name').value).toBe('Orbo-Home');
    expect(field('Password').value).toBe('maple-harbor-7319');
    expect(field('Password').type).toBe('password');
    expect((screen.getByLabelText('Country') as HTMLSelectElement).value).toBe('FR');
    expect(screen.getByRole('img', { name: 'QR code for Orbo-Home' })).toBeTruthy();
    expect(draft?.networks.map((n) => [n.network, n.ssid, n.bands.join('+')])).toEqual([
      ['lan', 'Orbo-Home', '2g+5g+6g'],
      ['guest', 'Orbo-Guest', '2g+5g'],
      ['iot', 'Orbo-IoT', '2g'],
    ]);
  });

  it('shows the password and makes a new one', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const [show] = screen.getAllByRole('button', { name: 'Show password' });
    await fireEvent.click(show!);
    expect(show!.getAttribute('aria-pressed')).toBe('true');
    expect(field('Password').type).toBe('text');
    await fireEvent.click(screen.getAllByRole('button', { name: 'New password' })[0]!);
    expect(field('Password').value).not.toBe('maple-harbor-7319');
    expect(home()?.key).toMatch(/^[a-z]+-[a-z]+-[a-z]+-\d{4}$/);
    expect(screen.getByText('Devices will need to rejoin.')).toBeTruthy();
  });

  it('checks the key length and the SSID in bytes', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await type('Password', 'short');
    expect(screen.getByText('Use at least 8 characters (5 now).')).toBeTruthy();
    expect(valid).toBe(false);
    expect(screen.queryByRole('img', { name: /QR code/ })).toBeNull();
    await type('Password', 'maple-harbor-7319');
    await type('Network name', 'Café ☕ '.repeat(4));
    expect(screen.getByText(/Too long: 40 bytes/)).toBeTruthy();
    expect(valid).toBe(false);
  });

  it('splits the name by band and toggles bands', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(screen.getByRole('switch', { name: /One name on all bands/ }));
    expect(home()?.band_ssids).toEqual({ '5g': 'Orbo-Home-5G', '6g': 'Orbo-Home-6G' });
    expect(field('Network name on 2.4 GHz').value).toBe('Orbo-Home');
    await type('Network name on 5 GHz', 'Orbo-Fast');
    await fireEvent.click(screen.getByRole('button', { name: /6 GHz/ }));
    expect(home()?.bands).toEqual(['2g', '5g']);
    expect(home()?.band_ssids).toEqual({ '5g': 'Orbo-Fast' });
    await fireEvent.click(screen.getByRole('switch', { name: /One name on all bands/ }));
    expect(home()?.band_ssids).toBeUndefined();
  });

  it('turns the guest network off (kept, disabled) and removes the smart-home one', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(screen.getByRole('switch', { name: /Add a guest network/ }));
    expect(draft?.networks.find((n) => n.network === 'guest')?.enabled).toBe(false);
    await fireEvent.click(screen.getByRole('button', { name: 'Remove' }));
    expect(draft?.networks.find((n) => n.network === 'iot')?.enabled).toBe(false);
    expect(screen.getByRole('button', { name: 'Add' })).toBeTruthy();
  });

  it('maps the router’s issues to the fields and stays', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const validate = vi.spyOn(backend.wizard, 'validate').mockResolvedValue(
      ok({
        valid: false,
        errors: [
          { step: 'wifi', field: 'wifi.networks.1.key', code: 'too-short' },
          { step: 'lan', field: 'lan.address', code: 'bad-value' },
        ],
        warnings: [],
        changes: [],
      }),
    );
    expect(await next!()).toBe(false);
    expect(validate.mock.calls[0]![0].wifi?.networks).toHaveLength(3);
    expect(screen.getByText(/Use at least 8 characters/)).toBeTruthy();
    expect(document.activeElement).toBe(field('Guest password'));
    validate.mockResolvedValue(ok({ valid: true, errors: [], warnings: [], changes: [] }));
    await type('Guest password', 'sunny-guest-2027');
    expect(await next!()).toBe(true);
  });

  it('passes the real mock validation and resumes from the draft', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(await next!()).toBe(true);
    const saved = structuredClone(draft!);
    saved.networks[0]!.ssid = 'Maison';
    cleanup();
    mount(saved);
    await waitFor(() => expect(field('Network name').value).toBe('Maison'));
  });

  it('only explains itself in mesh node mode', async () => {
    mount(undefined, 'meshNode');
    await waitFor(() => expect(valid).toBe(true));
    expect(screen.getByText('Wi-Fi comes from the main router.')).toBeTruthy();
    expect(draft).toBeUndefined();
  });
});
