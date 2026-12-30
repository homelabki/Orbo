import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import type { WizardInternet } from '$api';
import { ok } from '../../../api/errors';
import { backend, resetDemo } from '../../../mock/backend';
import { features } from '$lib/states/features.svelte';
import { resetDraft } from '../draft.svelte';
import type { StepView } from '../steps';
import Internet from '../steps/Internet.svelte';
import { defaultDual, dualErrors, dualFor, issueMessage, preview, probeCache, wiredOrder } from './plan';

describe('dual WAN plan', () => {
  it('turns the order into metrics, and load balancing into weights', () => {
    const d = defaultDual();
    expect(dualFor(d, false).members).toEqual([
      { interface: 'wan', metric: 1, weight: 3 },
      { interface: 'wan2', metric: 2, weight: 1 },
    ]);
    const swapped = {
      ...d,
      members: [d.members[1]!, d.members[0]!].map((m, i) => ({ ...m, metric: i + 1 })),
    };
    expect(wiredOrder(swapped)).toEqual(['wan2', 'wan']);
    expect(dualFor({ ...swapped, policy: 'balance' }, true).members).toEqual([
      { interface: 'wan2', metric: 1, weight: 1 },
      { interface: 'wan', metric: 1, weight: 3 },
      { interface: 'wwan', metric: 2, weight: 1 },
    ]);
    // A plan from the router lists the Wi-Fi backup too: the wired order is kept.
    expect(
      wiredOrder({ ...d, members: [...d.members, { interface: 'wwan', metric: 3, weight: 1 }] }),
    ).toEqual(['wan', 'wan2']);
  });

  it('checks targets, timings, shares and the Wi-Fi backup', () => {
    const d = {
      ...defaultDual(),
      track_ip: ['1.1.1.1', 'x', '8.8.8.8', '9.9.9.9', '1.0.0.1'],
      interval: 0,
      down: 11,
    };
    d.members = [{ ...d.members[0]!, weight: 0 }, d.members[1]!];
    expect(
      dualErrors(d, { radio: 'radio0', ssid: '', hidden: true, encryption: 'psk2', backup: true }),
    ).toEqual({
      'internet.dual.members.0.weight': { code: 'out-of-range' },
      'internet.dual.track_ip': { code: 'too-many', params: { max: 4 } },
      'internet.dual.track_ip.1': { code: 'bad-value' },
      'internet.dual.interval': { code: 'out-of-range' },
      'internet.dual.down': { code: 'out-of-range' },
      'internet.wwan.ssid': { code: 'name-required' },
    });
    expect(issueMessage('internet.dual.members.0.weight', { code: 'out-of-range' })).toBe(
      'Use a share from 1 to 1000.',
    );
    expect(issueMessage('internet.dual.track_ip.2', { code: 'bad-value' })).toMatch(/ping target/);
  });

  it('previews the mwan3 sections', () => {
    const v: WizardInternet = {
      mode: 'dual',
      uplinks: [
        { interface: 'wan', proto: 'dhcp' },
        { interface: 'wan2', proto: 'dhcp' },
      ],
      dual: dualFor(defaultDual(), true),
      wwan: { radio: 'radio0', ssid: 'Neighbour-5G', hidden: false, encryption: 'psk2', backup: true },
    };
    const text = preview(v, {});
    expect(text).toContain("config policy 'failover'  list use_member 'wan_m1_w3' 'wan2_m2_w1' 'wwan_m3_w1'");
    expect(text).toContain("list track_ip '1.1.1.1' '9.9.9.9'  option interval '5'  option down '3'");
    expect(text).toContain("option ssid 'Neighbour-5G'");
  });
});

describe('Dual WAN details page', () => {
  let draft: WizardInternet | undefined;
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;
  let view: StepView | null = null;

  function mount() {
    render(Internet, {
      draft: undefined,
      onChange: (v: WizardInternet) => (draft = v),
      onValid: (v: boolean) => (valid = v),
      goTo: () => {},
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
      setView: (v: StepView | null) => (view = v),
    } as never);
  }
  const field = (label: string) => screen.getByLabelText(label) as HTMLInputElement;

  async function openDetails() {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(view?.next).toBe('Dual WAN details');
    expect(await next!()).toBe(false);
    await screen.findByText('Which line comes first');
  }

  beforeEach(async () => {
    resetDemo();
    sessionStorage.clear();
    resetDraft();
    probeCache.clear();
    features.list = null;
    features.error = null;
    valid = false;
    next = null;
    view = null;
    draft = undefined;
    await backend.session.login('root', 'demo');
  });
  afterEach(async () => {
    cleanup();
    vi.restoreAllMocks();
    await backend.session.logout();
  });

  it('opens on Next with its own heading, and Back returns to the connections', async () => {
    await openDetails();
    expect(view?.title).toBe('How should the two connections work together?');
    expect(screen.getByText('Internet · 2 of 2')).toBeTruthy();
    expect(screen.getByText('Uses mwan3, installed')).toBeTruthy();
    expect(screen.getByRole('radio', { name: 'Failover' }).getAttribute('aria-checked')).toBe('true');
    expect(screen.getByText('Use Fiber; switch to Cable only if Fiber stops working.')).toBeTruthy();
    view!.back!();
    await screen.findByRole('radio', { name: 'Two connections' });
    expect(view?.next).toBe('Dual WAN details');
  });

  it('reorders the lines, edits the checks and moves on', async () => {
    await openDetails();
    expect((screen.getByRole('button', { name: 'Move Fiber up' }) as HTMLButtonElement).disabled).toBe(true);
    await fireEvent.click(screen.getByRole('button', { name: 'Move Fiber down' }));
    expect(screen.getByText('Use Cable; switch to Fiber only if Cable stops working.')).toBeTruthy();
    expect(draft?.dual?.members).toEqual([
      { interface: 'wan2', metric: 1, weight: 3 },
      { interface: 'wan', metric: 2, weight: 3 },
    ]);

    await fireEvent.click(screen.getByRole('button', { name: 'Remove 9.9.9.9' }));
    expect((screen.getByRole('button', { name: 'Remove 1.1.1.1' }) as HTMLButtonElement).disabled).toBe(true);
    await fireEvent.click(screen.getByRole('button', { name: 'Add target' }));
    await fireEvent.input(field('Address to ping'), { target: { value: '8.8.8' } });
    await fireEvent.keyDown(field('Address to ping'), { key: 'Enter' });
    expect(screen.getByText('Type an IPv4 address, e.g. 8.8.8.8.')).toBeTruthy();
    await fireEvent.input(field('Address to ping'), { target: { value: '8.8.8.8' } });
    await fireEvent.keyDown(field('Address to ping'), { key: 'Enter' });
    expect(screen.getByText('Google')).toBeTruthy();

    await fireEvent.input(field('Check every'), { target: { value: '10' } });
    expect(screen.getByText('With these values a dead line is noticed in about 30 seconds.')).toBeTruthy();
    await fireEvent.input(field('Switch after'), { target: { value: '20' } });
    expect(valid).toBe(false);
    await fireEvent.focusOut(field('Switch after'));
    expect(screen.getByText('Switch after 1 to 10 missed checks.')).toBeTruthy();
    await fireEvent.input(field('Switch after'), { target: { value: '2' } });
    expect(valid).toBe(true);
    expect(draft?.dual).toMatchObject({ track_ip: ['1.1.1.1', '8.8.8.8'], interval: 10, down: 2 });
    expect(await next!()).toBe(true);
  });

  it('shares by weight in load balancing', async () => {
    await openDetails();
    await fireEvent.click(screen.getByRole('radio', { name: 'Load balancing' }));
    // The demo's members have the same weight (3).
    expect(screen.getByText('Share traffic evenly across both.')).toBeTruthy();
    await fireEvent.input(field('Share for Cable'), { target: { value: '1' } });
    expect(screen.getByText('Share traffic across both, weighted 3:1.')).toBeTruthy();
    expect(draft?.dual).toMatchObject({
      policy: 'balance',
      members: [
        { interface: 'wan', metric: 1, weight: 3 },
        { interface: 'wan2', metric: 1, weight: 1 },
      ],
    });
  });

  it('adds a Wi-Fi backup, hidden networks included', async () => {
    await openDetails();
    await fireEvent.click(await screen.findByRole('radio', { name: /Neighbour-5G/ }));
    expect(valid).toBe(false);
    await fireEvent.input(field('Password for Neighbour-5G'), { target: { value: 'garden-gate-1984' } });
    expect(valid).toBe(true);
    expect(screen.getByText('Joins Neighbour-5G only when Fiber and Cable are both down.')).toBeTruthy();
    expect(draft?.wwan).toMatchObject({ ssid: 'Neighbour-5G', backup: true });
    expect(draft?.dual?.members.at(-1)).toEqual({ interface: 'wwan', metric: 3, weight: 1 });

    await fireEvent.click(screen.getByRole('radio', { name: /Other network/ }));
    await fireEvent.input(field('Network name'), { target: { value: 'Attic' } });
    await fireEvent.input(field('Password'), { target: { value: 'attic-pass-42' } });
    expect(draft?.wwan).toMatchObject({ ssid: 'Attic', hidden: true, encryption: 'psk2', backup: true });

    await fireEvent.click(screen.getByLabelText('Use as third backup'));
    expect(draft?.wwan).toBeUndefined();
    expect(draft?.dual?.members).toHaveLength(2);
    expect(valid).toBe(true);
  });

  // router packages (#403): the router installs mwan3 after the setup.
  it('does not block when mwan3 is missing: it comes after the setup', async () => {
    vi.spyOn(backend.features, 'list').mockResolvedValue(
      ok([{ id: 'mwan3', installed: false, packages: ['mwan3'] }]),
    );
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(await next!()).toBe(false);
    await screen.findByText('Uses mwan3, installed after the setup');
    expect(screen.getByText('Which line comes first')).toBeTruthy();
    expect(valid).toBe(true);
  });

  it('maps the router’s issues to the details fields', async () => {
    await openDetails();
    vi.spyOn(backend.wizard, 'validate').mockResolvedValue(
      ok({
        valid: false,
        errors: [{ step: 'internet', field: 'internet.dual.interval', code: 'out-of-range' }],
        warnings: [],
        changes: [],
      }),
    );
    expect(await next!()).toBe(false);
    expect(screen.getByText('Check every 1 to 60 seconds.')).toBeTruthy();
    expect(document.activeElement).toBe(field('Check every'));
  });
});
