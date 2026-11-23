import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import type { WizardMesh } from '$api';
import { err, ok } from '../../../api/errors';
import { backend, resetDemo } from '../../../mock/backend';
import { resetDraft } from '../draft.svelte';
import Mesh from '../steps/Mesh.svelte';
import { digitsOf, formatCode, formatLeft, readJoin, saveJoin } from './plan';

describe('mesh plan', () => {
  it('reads codes as typed or pasted', () => {
    expect(digitsOf('482 913')).toBe('482913');
    expect(digitsOf('Code: 482-913-7')).toBe('482913');
    expect(formatCode('4829')).toBe('482 9');
    expect(formatCode('482')).toBe('482');
    expect(formatLeft(599_200)).toBe('10:00');
    expect(formatLeft(65_000)).toBe('1:05');
    expect(formatLeft(-1)).toBe('0:00');
  });

  it('keeps the pairing shown after a reload, for its ticket only', () => {
    const info = {
      mesh_id: 'orbo-mesh',
      ticket: 't1',
      main: { hostname: 'orbo-home', address: '192.168.1.1' },
      networks: ['Orbo-Home'],
      deadline: 5,
    };
    saveJoin(info);
    expect(readJoin('t1')).toEqual(info);
    expect(readJoin('t2')).toBeNull();
  });
});

describe('Join a mesh step', () => {
  let draft: WizardMesh | undefined;
  let valid = false;
  let mode: string | undefined;
  let went: string | undefined;
  let next: (() => boolean | Promise<boolean>) | null = null;

  function mount(start?: WizardMesh) {
    render(Mesh, {
      draft: start,
      mode: 'meshNode',
      onChange: (v: WizardMesh) => (draft = v),
      onValid: (v: boolean) => (valid = v),
      setMode: (m: string) => (mode = m),
      goTo: (id: string) => (went = id),
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
    } as never);
  }
  const code = () => screen.getByLabelText('Pairing code') as HTMLInputElement;
  const pairBtn = () => screen.getByRole('button', { name: 'Pair' }) as HTMLButtonElement;

  beforeEach(async () => {
    resetDemo();
    sessionStorage.clear();
    resetDraft();
    valid = false;
    draft = mode = went = undefined;
    await backend.session.login('root', 'demo');
  });
  afterEach(async () => {
    cleanup();
    vi.restoreAllMocks();
    await backend.session.logout();
  });

  it('finds the mesh, pairs with the code and counts the ticket down', async () => {
    mount();
    const net = await screen.findByRole('radio', { name: /Orbo-Home mesh/ });
    expect((net as HTMLInputElement).checked).toBe(true);
    expect(screen.getByText('orbo-home · 192.168.1.1')).toBeTruthy();
    expect(screen.getByText('Connect a cable to the main router for the pairing.')).toBeTruthy();
    expect(valid).toBe(false);
    expect(pairBtn().disabled).toBe(true);

    await fireEvent.input(code(), { target: { value: '482913' } });
    expect(code().value).toBe('482 913');
    await fireEvent.click(screen.getByRole('radio', { name: /Cable backhaul/ }));
    await fireEvent.click(pairBtn());
    await screen.findByText('Paired with orbo-home.');
    expect(screen.getByText('Wi-Fi copied: Orbo-Home, Orbo-Guest, Orbo-IoT.')).toBeTruthy();
    expect(screen.getByText(/Finish the setup within 10:00/)).toBeTruthy();
    expect(valid).toBe(true);
    expect(draft).toMatchObject({ mode: 'node', mesh_id: 'orbo-mesh', backhaul: 'wired' });
    expect(draft?.mode === 'node' && draft.ticket).toMatch(/^mt/);

    await fireEvent.click(screen.getByRole('radio', { name: /Wireless backhaul/ }));
    expect(draft).toMatchObject({ backhaul: 'wireless' });

    // Ten minutes later the ticket is gone.
    const t0 = Date.now();
    vi.spyOn(Date, 'now').mockReturnValue(t0 + 601_000);
    await waitFor(() => expect(valid).toBe(false), { timeout: 2500 });
    expect(screen.getByText(/The pairing expired before the setup was applied/)).toBeTruthy();
  });

  it('takes a pasted code', async () => {
    mount();
    await screen.findByRole('radio', { name: /Orbo-Home mesh/ });
    const data = { getData: () => 'Your code: 482-913' };
    await fireEvent.paste(code(), { clipboardData: data });
    expect(code().value).toBe('482 913');
    expect(pairBtn().disabled).toBe(false);
  });

  it('says what went wrong: wrong code, locked out, expired', async () => {
    mount();
    await screen.findByRole('radio', { name: /Orbo-Home mesh/ });
    await fireEvent.input(code(), { target: { value: '111111' } });
    await fireEvent.click(pairBtn());
    await screen.findByText(/Wrong code\. Check the 6 digits on the main router \(4 tries left\)/);
    expect(document.activeElement).toBe(code());
    for (let i = 0; i < 4; i++) {
      await fireEvent.input(code(), { target: { value: '111111' } });
      await fireEvent.click(pairBtn());
      await waitFor(() => expect(pairBtn().textContent).toContain('Pair'));
    }
    await screen.findByText(/Too many wrong codes/);
    expect(pairBtn().disabled).toBe(true);

    vi.spyOn(backend.mesh, 'join').mockResolvedValue(
      err('invalid', 'expired', { call: 'orbo.mesh.join', fields: { code: 'expired' } }),
    );
    await fireEvent.input(code(), { target: { value: '222222' } });
    expect(pairBtn().disabled).toBe(false);
    await fireEvent.click(pairBtn());
    await screen.findByText(/This code has expired/);
    expect(valid).toBe(false);
  });

  it('checks the node plan with the router on Next', async () => {
    mount();
    await screen.findByRole('radio', { name: /Orbo-Home mesh/ });
    await fireEvent.input(code(), { target: { value: '482913' } });
    await fireEvent.click(pairBtn());
    await screen.findByText('Paired with orbo-home.');
    const validate = vi.spyOn(backend.wizard, 'validate');
    expect(await next!()).toBe(true);
    expect(validate.mock.calls[0]![0]).toMatchObject({ mesh: { mode: 'node', mesh_id: 'orbo-mesh' } });
    expect(validate.mock.calls[0]![0]).not.toHaveProperty('wifi');
    validate.mockResolvedValue(
      ok({
        valid: false,
        errors: [{ step: 'internet', field: 'mesh.ticket', code: 'expired' }],
        warnings: [],
        changes: [],
      }),
    );
    expect(await next!()).toBe(false);
    expect(screen.getByText(/The pairing expired before the setup was applied/)).toBeTruthy();
    expect(valid).toBe(false);
  });

  it('goes back to main router mode', async () => {
    mount();
    await fireEvent.click(screen.getByRole('button', { name: 'Set up as a main router instead' }));
    expect(mode).toBe('router');
    expect(went).toBe('internet');
  });
});
