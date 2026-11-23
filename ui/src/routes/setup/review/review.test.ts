import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { backend, type WizardPlan } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend as mock, resetDemo } from '../../../mock/backend';
import { resetDraft, setSection, wizard } from '../draft.svelte';
import type { StepId, WizardMode } from '../steps';
import Review from '../steps/Review.svelte';
import { buildPlan, issueText, meshOf, portsLine, stepFor } from './plan';

const PASSWORD = 'correct-horse-battery';

const base = (): WizardPlan => ({
  admin: { ssh: { key_only: false, keys: [] } },
  ports: { roles: { wan: 'wan', lan1: 'lan' } },
  internet: { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] },
  lan: {
    address: '192.168.1.1',
    mask: 24,
    dhcp: { start: '192.168.1.100', end: '192.168.1.249', leasetime: 12 },
    domain: 'lan',
    dns: { mode: 'provider' },
  },
  wifi: { country: 'FR', networks: [] },
  system: { hostname: 'orbo-home', zonename: 'Europe/Paris', update_check: false, theme: 'system' },
  mesh: { mode: 'router' },
});

describe('plan', () => {
  it('takes each visited step from the draft and the router defaults for the rest', () => {
    const admin = { password: PASSWORD, ssh: { key_only: false, keys: [] } };
    const plan = buildPlan({ admin, welcome: { x: 1 } }, 'router', base());
    expect(plan.admin).toEqual(admin);
    expect(plan.lan).toEqual(base().lan);
    expect(plan.mesh).toEqual({ mode: 'router' });
    expect(Object.keys(plan).sort()).toEqual(['admin', 'internet', 'lan', 'mesh', 'ports', 'system', 'wifi']);
  });

  it('sends only admin, system and mesh for a mesh node, with the mesh answers from the internet section', () => {
    const plan = buildPlan(
      { internet: { mesh_id: 'orbo-home', ticket: 'tk', backhaul: 'wired' } },
      'meshNode',
      base(),
    );
    expect(plan).toEqual({
      admin: base().admin,
      system: base().system,
      mesh: { mode: 'node', mesh_id: 'orbo-home', ticket: 'tk', backhaul: 'wired' },
    });
    expect(meshOf({ mesh: { mesh_id: 'm', ticket: 't' } })).toEqual({
      mode: 'node',
      mesh_id: 'm',
      ticket: 't',
      backhaul: 'wireless',
    });
    expect(meshOf(undefined)).toEqual({ mode: 'node', mesh_id: '', ticket: '', backhaul: 'wireless' });
  });

  it('describes ports and issues in plain words', () => {
    expect(portsLine({ a: 'wan', b: 'wan2', c: 'lan', d: 'lan', e: 'iot', f: 'guest' })).toBe(
      '2 for internet, 2 for home devices, 1 for smart home, 1 for guests.',
    );
    expect(issueText({ step: 'admin', field: 'admin.password', code: 'required' })).toBe('This is missing.');
    expect(issueText({ step: 'lan', field: 'lan.x', code: 'odd' })).toBe('Check this value (odd).');
    expect(stepFor('internet', ['welcome', 'admin', 'wifi', 'system', 'review'])).toBe('welcome');
    expect(stepFor('lan', ['lan'])).toBe('lan');
  });
});

describe('Review step', () => {
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;
  let went: StepId | null = null;

  function mount(mode: WizardMode = 'router') {
    render(Review, {
      draft: undefined,
      mode,
      onChange: () => {},
      onValid: (v: boolean) => (valid = v),
      setMode: () => {},
      goTo: (id: StepId) => (went = id),
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
    });
  }

  beforeEach(async () => {
    resetDemo();
    mock.demo.firstRun();
    sessionStorage.clear();
    resetDraft();
    valid = false;
    next = null;
    went = null;
    await backend.session.login('root', 'demo');
    await apply.refresh();
  });
  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
  });

  it('blocks Apply until the admin password is set, and Edit goes to that step', async () => {
    mount();
    await screen.findByText('1 thing to fix before applying.');
    expect(valid).toBe(false);
    expect(screen.getByText('admin.password')).toBeTruthy();
    const edits = screen.getAllByRole('button', { name: 'Edit Admin password' });
    await fireEvent.click(edits[0]!);
    expect(went).toBe('admin');
    expect(await next!()).toBe(false);
  });

  it('shows a card per step from the router defaults and lists the changes', async () => {
    setSection('admin', { password: PASSWORD, ssh: { key_only: false, keys: [] } });
    mount();
    await screen.findByText('Safe apply.');
    await waitFor(() => expect(valid).toBe(true));
    for (const h of ['Admin password', 'Ports', 'Internet', 'Home network', 'Wi-Fi', 'System'])
      expect(screen.getByRole('heading', { name: h })).toBeTruthy();
    expect(screen.getByText('New password set')).toBeTruthy();
    expect(screen.getByText('Dual WAN failover')).toBeTruthy();
    expect(screen.getByText('Orbo-Home')).toBeTruthy();
    expect(screen.getByText('Encrypted (Quad9 + Cloudflare)')).toBeTruthy();
  });

  it('applies, keeps and finishes: the router is set up', async () => {
    setSection('admin', { password: PASSWORD, ssh: { key_only: false, keys: [] } });
    setSection('system', {
      hostname: 'new-name',
      zonename: 'Europe/Paris',
      update_check: true,
      theme: 'system',
    });
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const done = next!();
    const keep = await screen.findByRole('button', { name: 'Keep changes' });
    expect(valid).toBe(false);
    await fireEvent.click(keep);
    expect(await done).toBe(false);
    await screen.findByText('Your router is ready.');
    const s = await backend.wizard.status();
    expect(s.ok && s.data).toMatchObject({ configured: true, password_set: true, pending: false });
    expect(wizard.sections.system).toMatchObject({ hostname: 'new-name' });
  });

  it('finishes straight away when the answers match the router (only the password is new)', async () => {
    setSection('admin', { password: PASSWORD, ssh: { key_only: false, keys: [] } });
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(
      screen.getByText('Your answers match the current settings: applying only finishes the setup.'),
    ).toBeTruthy();
    expect(await next!()).toBe(false);
    await screen.findByText('Your router is ready.');
    await fireEvent.click(screen.getByRole('button', { name: 'Go to the dashboard' }));
    expect(location.hash).toBe('#/');
  });

  it('shows the reconnect guide when the address and Wi-Fi change', async () => {
    const d = await backend.wizard.defaults();
    if (!d.ok) throw new Error('defaults');
    setSection('admin', { password: PASSWORD, ssh: { key_only: false, keys: [] } });
    setSection('lan', {
      ...d.data.lan!,
      address: '192.168.2.1',
      dhcp: { start: '192.168.2.100', end: '192.168.2.249', leasetime: 12 },
    });
    setSection('wifi', {
      ...d.data.wifi!,
      networks: d.data.wifi!.networks.map((n) => (n.network === 'lan' ? { ...n, ssid: 'New-Home' } : n)),
    });
    mount();
    await waitFor(() => expect(valid).toBe(true));
    void next!();
    await screen.findByRole('button', { name: 'Keep changes' });
    expect(screen.getByText('Your Wi-Fi changes. Reconnect to keep going')).toBeTruthy();
    expect(screen.getByText('Join New-Home')).toBeTruthy();
    expect(screen.getByRole('img', { name: 'QR code to join New-Home' })).toBeTruthy();
    expect(screen.getByText('http://192.168.2.1:8888')).toBeTruthy();
    expect(screen.getByText('Press Keep changes')).toBeTruthy();
  });

  it('a revert brings the review back with the draft intact and nothing staged', async () => {
    setSection('admin', { password: PASSWORD, ssh: { key_only: false, keys: [] } });
    setSection('system', { hostname: 'other', zonename: 'UTC', update_check: false, theme: 'system' });
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const done = next!();
    await fireEvent.click(await screen.findByRole('button', { name: 'Revert now' }));
    expect(await done).toBe(false);
    await screen.findByText('Changes reverted.');
    await waitFor(() => expect(valid).toBe(true));
    expect(wizard.sections.admin).toMatchObject({ password: PASSWORD });
    const st = await backend.apply.status();
    expect(st.ok && st.data.state).toBe('idle');
    const s = await backend.wizard.status();
    expect(s.ok && s.data.configured).toBe(false);
  });
});
