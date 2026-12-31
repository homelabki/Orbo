// switch mode (#401) in the screens: roles, the dense panel, the wizard's steps and plan, hidden screens, rates.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import type { PortInfo, PortRole, WizardPlan } from '$api';
import PortPanel from '$lib/components/PortPanel.svelte';
import { loadSwitchMode, switchMode } from '$lib/switch-mode.svelte';
import { backend, resetDemo } from '../../../mock/backend';
import { modeOf, modeStep } from '../../internet/mode';
import { portRates, reading } from '../../lan/rates';
import { goTo, resetDraft, seedSwitch, setSection, steps, wizard } from '../draft.svelte';
import { buildPlan, portsLine } from '../review/plan';
import Ports from '../steps/Ports.svelte';
import { cutsConnection, panelPort, ranges, rolesForMode, switchMapping } from './roles';

const port = (n: number, p: Partial<PortInfo> = {}): PortInfo => ({
  device: `lan${n}`,
  label: String(n),
  index: n - 1,
  role: 'lan',
  suggested: 'lan',
  carrier: true,
  speed: 1000,
  devices: 0,
  is_request_port: false,
  ...p,
});

beforeEach(async () => {
  resetDraft();
  resetDemo();
  await backend.session.login('root', 'demo');
});
afterEach(() => {
  cleanup();
  resetDemo();
});

describe('roles', () => {
  it('a trunk keeps this page, and does not exist on a router', () => {
    const here = port(3, { is_request_port: true });
    expect(cutsConnection(here, 'trunk')).toBe(false);
    expect(cutsConnection(here, 'iot')).toBe(true);
    expect(rolesForMode({ a: 'trunk', b: 'guest' }, false)).toEqual({ a: 'lan', b: 'guest' });
    expect(rolesForMode({ a: 'wan', b: 'trunk' }, true)).toEqual({ a: 'lan', b: 'trunk' });
  });

  it('writes long port lists as ranges and the VLANs of a trunk', () => {
    expect(ranges([1, 3, 4, 5, 6, 8, 9].map((n) => port(n)))).toBe('1, 3–6, 8, 9');
    const m = switchMapping([port(1), port(2)], { lan1: 'trunk', lan2: 'guest' });
    expect(m).toMatch(/vlan '1' {2}list ports 'lan1:u\*'/);
    expect(m).toMatch(/vlan '40' {2}list ports 'lan1:t' 'lan2:u\*'/);
  });
});

it('the dense panel names every port and moves by column and row', async () => {
  const onSelect = vi.fn();
  const ports = Array.from({ length: 52 }, (_, i) => panelPort(port(i + 1, i ? {} : { uplink: true })));
  render(PortPanel, { ports, onSelect });
  expect(screen.getAllByRole('button')).toHaveLength(52);
  expect(screen.getAllByRole('list')).toHaveLength(5);
  const first = screen.getByRole('button', { name: 'Port 1, LAN, 1 Gbps, Main router' });
  first.focus();
  await fireEvent.keyDown(first, { key: 'ArrowRight' });
  expect(document.activeElement?.textContent).toContain('Port 3,');
  await fireEvent.keyDown(document.activeElement!, { key: 'ArrowDown' });
  expect(document.activeElement?.textContent).toContain('Port 4,');
});

describe('wizard', () => {
  it('starts in switch mode when the router says so, but keeps an answer', () => {
    seedSwitch({ switch: true, radios: false });
    expect(steps().map((s) => s.id)).toEqual(['welcome', 'admin', 'ports', 'system', 'review']);
    seedSwitch({ switch: true, radios: true });
    expect(steps().map((s) => s.id)).toContain('wifi');
    setSection('internet', { mode: 'single', uplinks: [] });
    seedSwitch({ switch: true, radios: false });
    expect(steps()).toHaveLength(8);
    resetDraft();
    goTo('internet');
    seedSwitch({ switch: true, radios: false });
    expect(wizard.sections.internet).toBeUndefined();
  });

  it('plans the roles of the mode chosen last', () => {
    const base = { admin: {}, system: {} } as WizardPlan;
    const roles: Record<string, PortRole> = { a: 'wan', b: 'trunk' };
    const plan = (mode: string) =>
      buildPlan({ ports: { roles }, internet: { mode, uplinks: [] } }, base).ports;
    expect(plan('switch')!.roles).toEqual({ a: 'lan', b: 'trunk' });
    expect(plan('single')!.roles).toEqual({ a: 'wan', b: 'lan' });
    expect(portsLine({ a: 'trunk', b: 'lan' })).toContain('1 for the router and access points');
  });

  it('Port roles: warns when no trunk brings Guests, and offers the router', async () => {
    backend.demo.switchScenario({ ports: 28 });
    await backend.session.login('root', 'demo');
    setSection('internet', { mode: 'switch', uplinks: [] });
    const roles = Object.fromEntries(
      Array.from({ length: 28 }, (_, i) => [`lan${i + 1}`, i === 8 ? 'guest' : 'lan'] as [string, PortRole]),
    );
    render(Ports, {
      draft: { roles },
      onChange: vi.fn(),
      onValid: vi.fn(),
      goTo,
      registerNext: vi.fn(),
      setView: vi.fn(),
    });
    await waitFor(() => screen.getByText('No port brings Guests or Smart home here.'));
    const radios = within(screen.getByRole('radiogroup')).getAllByRole('radio');
    expect(radios).toHaveLength(5);
    await fireEvent.click(radios[2]!); // port 1, the main router's, to Guests
    await waitFor(() => screen.getByText('The main router is on port 1.'));
    await fireEvent.click(screen.getByRole('button', { name: 'Use it as a router instead' }));
    await waitFor(() => expect(screen.getByRole('radio', { name: /^Internet/ })));
    expect(wizard.sections.internet).toMatchObject({ mode: 'single' });
  });
});

it('hides the screens a switch has no use for', async () => {
  await loadSwitchMode();
  expect([switchMode.on, switchMode.hides('firewall')]).toEqual([false, false]);
  backend.demo.switchScenario();
  await backend.session.login('root', 'demo');
  await loadSwitchMode();
  expect(
    ['internet', 'firewall', 'exposure', 'wifi', 'dns', 'traffic'].every((i) => switchMode.hides(i)),
  ).toBe(true);
  expect(['dashboard', 'lan', 'clients', 'settings', 'logs'].some((i) => switchMode.hides(i))).toBe(false);
});

it('mode: in and out through the wizard', () => {
  const cfg = (role?: string) =>
    ({ orbo: role ? { mesh: { '.name': 'mesh', '.type': 'mesh', role } } : {} }) as never;
  expect(modeOf(cfg('switch'))).toBe('switch');
  expect(modeStep(cfg(), 'switch')).toEqual({ kind: 'wizard', satellite: 'switch' });
  expect(modeStep(cfg('switch'), 'router')).toEqual({ kind: 'wizard', satellite: false });
  expect(modeStep(cfg('main'), 'switch')).toEqual({ kind: 'blocked', reason: 'main' });
});

it('port traffic from two readings, from the device’s side', () => {
  const a = reading([port(1, { rx_bytes: 0, tx_bytes: 0 }), port(2, { rx_bytes: 9, tx_bytes: 9 })], 0);
  const b = reading(
    [port(1, { rx_bytes: 125, tx_bytes: 1250 }), port(2, { rx_bytes: 0, tx_bytes: 9 })],
    1000,
  );
  expect(portRates(a, b)).toEqual({ lan1: { down: 10_000, up: 1000 } });
  expect(portRates(b, b)).toEqual({});
});
