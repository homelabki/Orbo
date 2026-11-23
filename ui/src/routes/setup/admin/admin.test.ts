import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { backend, ok, type WizardAdmin } from '$api';
import Admin from '../steps/Admin.svelte';
import { keyLines, parseKey, sha256 } from './sshkey';
import { strength } from './strength';

// Throwaway public keys made with ssh-keygen for these tests; fingerprints from `ssh-keygen -lf`.
const ED25519 = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICDTLxiVhH57JaMO6RzPbWGsizRfuW2hDnB2P2f91rdY sam@laptop';
const ECDSA =
  'ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBOXJMadI2b7hji9Z4BNW4xylq1PkL3tGzVdaySbX63ANljLpgwfa4cxBL0xnqx/y8iuuin2nFrSJSm2lNXvSaUHNh4yd+MH94bA1H60qHQMZxeRTJ2/qkpTGCgeAxWdB3g== sam@laptop';
const RSA2048 =
  'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDNrJ3sg7R2cU73vB5DUc37zj3+WeeTY4dksYe6JvXiPMijjD8Pxhk/A/FVo2vO7GVs4+7z0piXm+TAAjTd7x42xMYMmzbSRhlMDG31BwzM5jjtTFMDyxXtyQDKpSSrNoBPmeDpkU7H/KOQkXlQR4nxn21D8NoJeZCnZlEvxlFQ7Chp4o9N0WwrDiF+qrBl8VJ3tFZpRQsqGJSvv9E+MM+WqncZFGz+Hna3QCgRj6R/bfhXRQ+ZfjAPvt46aRaJ5+TtpvpYu83RsoWIr6qwwyyBMigZSgotkh1Fg7GO2pU3OOolfFNMPYJ2cyX0pivKX7rGRn0zeVuemyAhKhmWZgvR sam@laptop';
const RSA1024 =
  'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQDaufFUOlA2qgR4i+kscy1FBzArBbNpgidxtmqweEUb+w7OSoZfn43dI4839CRFciixj+7otWrGUWpZjO90CUF7aKpzRT3D0N8n7iTvoW1eOGblpnLuKSRypPDCgEXbWzdD+3RMuCLNGUAJ/X+2vp6YOofkimUtr410Vgck4A8Ffw== sam@laptop';

describe('strength', () => {
  it('rates by length, variety, words and common passwords', () => {
    expect(strength('')).toBe(0);
    expect(strength('Ab1!Ab1!x')).toBe(0); // 9 characters
    expect(strength('aaaaaaaaaaaa')).toBe(1);
    expect(strength('1234567890')).toBe(1);
    expect(strength('password123')).toBe(1);
    expect(strength('qwertyuiop')).toBe(1);
    expect(strength('Summer2024!')).toBe(1);
    expect(strength('correcthorse')).toBe(2);
    expect(strength('Tr0ub4dor&3')).toBe(2);
    expect(strength('maple-harbor-7319')).toBe(3);
    expect(strength('copper-lantern-river-42')).toBe(3);
    expect(strength('copper lantern river 42 maple harbor')).toBe(4);
  });
});

describe('ssh keys', () => {
  it('hashes like FIPS 180-4', () => {
    const hex = (b: Uint8Array) => [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
    expect(hex(sha256(new TextEncoder().encode('abc')))).toBe(
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(hex(sha256(new Uint8Array(0)))).toBe(
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
    expect(hex(sha256(new TextEncoder().encode('a'.repeat(100))))).toBe(
      '2816597888e4a0d3a36b82b83316ab32680eb8f00f8cd3b904d681246d285a0e',
    );
  });

  it('reads Ed25519, ECDSA and RSA keys with their OpenSSH fingerprint', () => {
    expect(parseKey(ED25519)).toEqual({
      ok: true,
      key: {
        kind: 'ED25519',
        bits: 256,
        comment: 'sam@laptop',
        fingerprint: 'SHA256:Px85WCsm9uDP/5esfixZhMYfplxO82lAiGEl+qKE7gg',
      },
    });
    expect(parseKey(ECDSA)).toMatchObject({
      ok: true,
      key: { kind: 'ECDSA', bits: 384, fingerprint: 'SHA256:R/hVCxwgu1+lMedXnR27jY405D0E7D0HUiwBCUMI7GE' },
    });
    expect(parseKey(RSA2048)).toMatchObject({
      ok: true,
      key: { kind: 'RSA', bits: 2048, fingerprint: 'SHA256:L1Q8m6TuRxdYPZZYzeySdEiBviy7V+zCuTz+iKNqrwk' },
    });
  });

  it('refuses short RSA, unknown types, damaged and pasted private keys', () => {
    expect(parseKey(RSA1024)).toEqual({ ok: false, error: 'rsa-short' });
    expect(parseKey('ssh-dss AAAAB3NzaC1kc3MAAAA= x')).toEqual({ ok: false, error: 'type' });
    expect(parseKey(ED25519.replace('ssh-ed25519', 'ssh-rsa'))).toEqual({ ok: false, error: 'damaged' });
    expect(parseKey(ED25519.slice(0, 60))).toEqual({ ok: false, error: 'damaged' });
    expect(parseKey('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----')).toEqual({ ok: false, error: 'format' });
    expect(parseKey('hello')).toEqual({ ok: false, error: 'format' });
  });

  it('splits a pasted block into one key per line', () => {
    expect(keyLines(`  ${ED25519}\r\n\n${ECDSA}\n`)).toEqual([ED25519, ECDSA]);
  });
});

describe('Admin step', () => {
  let draft: WizardAdmin | undefined;
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;

  function mount(passwordSet = true, start?: WizardAdmin) {
    draft = start;
    vi.spyOn(backend.wizard, 'status').mockResolvedValue(
      ok({ configured: passwordSet, password_set: passwordSet, steps: [], radios: [], pending: false }),
    );
    render(Admin, {
      draft: start,
      mode: 'router',
      onChange: (v: WizardAdmin) => (draft = v),
      onValid: (v: boolean) => (valid = v),
      setMode: () => {},
      goTo: () => {},
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
    });
  }
  const pw = () => screen.getByLabelText('New password');
  const again = () => screen.getByLabelText('Type it again');
  const keys = () => screen.getByLabelText('Your SSH public key');
  const keyOnly = () => screen.getByRole('switch', { name: 'Allow SSH with keys only' });
  const type = (el: HTMLElement, v: string) => fireEvent.input(el, { target: { value: v } });

  beforeEach(async () => {
    sessionStorage.clear();
    valid = false;
    next = null;
    await backend.session.login('root', 'demo');
  });
  afterEach(async () => {
    cleanup();
    vi.restoreAllMocks();
    await backend.session.logout();
  });

  it('keeps the current password when left empty, on a router that has one', async () => {
    mount(true);
    await waitFor(() => expect(valid).toBe(true));
    expect(screen.getByText('Leave both fields empty to keep the current password.')).toBeTruthy();
    expect(draft).toEqual({ ssh: { key_only: false, keys: [] } });
  });

  it('needs a password on a fresh router and unlocks Next at Fair, typed twice', async () => {
    mount(false);
    await waitFor(() => expect(draft).toBeDefined());
    expect(valid).toBe(false);
    await type(pw(), 'aaaaaaaaaaaa');
    await type(again(), 'aaaaaaaaaaaa');
    expect(screen.getByText('Weak')).toBeTruthy();
    expect(valid).toBe(false);
    expect(draft?.password).toBeUndefined();

    await type(pw(), 'copper-lantern-river-42');
    expect(screen.getByText('Good')).toBeTruthy();
    await type(again(), 'copper-lantern-river-4');
    await fireEvent.blur(again());
    expect(screen.getByText('The passwords do not match.')).toBeTruthy();
    expect(valid).toBe(false);
    await type(again(), 'copper-lantern-river-42');
    expect(screen.getByText('Both passwords match.')).toBeTruthy();
    expect(valid).toBe(true);
    expect(draft).toEqual({ password: 'copper-lantern-river-42', ssh: { key_only: false, keys: [] } });
  });

  it('shows and hides both passwords', async () => {
    mount(true);
    const toggle = screen.getByRole('button', { name: 'Show passwords' });
    expect(pw().getAttribute('type')).toBe('password');
    await fireEvent.click(toggle);
    expect(toggle.getAttribute('aria-pressed')).toBe('true');
    expect(pw().getAttribute('type')).toBe('text');
    expect(again().getAttribute('type')).toBe('text');
  });

  it('refuses keys only without a valid key, then warns once it is on', async () => {
    mount(true);
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(keyOnly());
    expect((keyOnly() as HTMLInputElement).checked).toBe(false);
    expect(screen.getByText('Add a valid key first')).toBeTruthy();

    await type(keys(), RSA1024);
    expect(screen.getByText('Not a valid key')).toBeTruthy();
    expect(valid).toBe(false);
    await fireEvent.click(keyOnly());
    expect((keyOnly() as HTMLInputElement).checked).toBe(false);

    await type(keys(), `${ED25519}\n${RSA2048}`);
    expect(screen.getAllByText('Key looks valid')).toHaveLength(2);
    expect(screen.getByText('ED25519 · sam@laptop · SHA256:Px85…E7gg')).toBeTruthy();
    expect(valid).toBe(true);
    await fireEvent.click(keyOnly());
    expect((keyOnly() as HTMLInputElement).checked).toBe(true);
    expect(screen.getByText('SSH will stop accepting the password')).toBeTruthy();
    expect(draft?.ssh).toEqual({ key_only: true, keys: [ED25519, RSA2048] });

    await type(keys(), '');
    expect(screen.getByText('Keys-only SSH needs at least one valid public key.')).toBeTruthy();
    expect(valid).toBe(false);
  });

  it('resumes from the draft', async () => {
    mount(false, { password: 'copper-lantern-river-42', ssh: { key_only: true, keys: [ED25519] } });
    await waitFor(() => expect(valid).toBe(true));
    expect((pw() as HTMLInputElement).value).toBe('copper-lantern-river-42');
    expect((keyOnly() as HTMLInputElement).checked).toBe(true);
  });

  it('maps the router’s issues for this step to the fields and stays', async () => {
    mount(true);
    await waitFor(() => expect(valid).toBe(true));
    const validate = vi.spyOn(backend.wizard, 'validate').mockResolvedValue(
      ok({
        valid: false,
        errors: [
          { step: 'admin', field: 'admin.ssh.keys.0', code: 'bad-key' },
          { step: 'lan', field: 'lan.address', code: 'bad-value' },
        ],
        warnings: [],
        changes: [],
      }),
    );
    await type(keys(), ED25519);
    expect(await next!()).toBe(false);
    expect(validate).toHaveBeenCalledOnce();
    expect(validate.mock.calls[0]![0].admin).toEqual({ ssh: { key_only: false, keys: [ED25519] } });
    expect(await screen.findByText('Line 1: The router did not accept this key.')).toBeTruthy();
    expect(document.activeElement).toBe(keys());

    validate.mockResolvedValue(ok({ valid: true, errors: [], warnings: [], changes: [] }));
    expect(await next!()).toBe(true);
  });
});
