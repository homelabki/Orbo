import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/svelte';
import { createRawSnippet, flushSync } from 'svelte';
import AreaChart from './AreaChart.svelte'; // chart tooltips (#308)
import Modal from './Modal.svelte';
import PortPanel from './PortPanel.svelte';
import Select from './Select.svelte';
import Stepper from './Stepper.svelte';
import Table from './Table.svelte';
import TextField from './TextField.svelte';
import Toggle from './Toggle.svelte';

const html = (markup: string) => createRawSnippet(() => ({ render: () => markup }));

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

describe('Toggle', () => {
  it('is a labelled switch that flips on click and reports the change', async () => {
    const onchange = vi.fn();
    render(Toggle, { label: 'Guest network', description: 'Visitors get internet only.', onchange });
    const sw = screen.getByRole('switch', { name: 'Guest network' });
    expect(sw).toHaveProperty('checked', false);
    expect(sw.getAttribute('aria-describedby')).toBeTruthy();
    expect(document.getElementById(sw.getAttribute('aria-describedby')!)?.textContent).toBe(
      'Visitors get internet only.',
    );
    await fireEvent.click(screen.getByText('Guest network'));
    expect(sw).toHaveProperty('checked', true);
    expect(onchange).toHaveBeenCalledTimes(1);
  });

  it('can be disabled', () => {
    render(Toggle, { label: 'VPN', disabled: true, checked: true });
    const sw = screen.getByRole('switch', { name: 'VPN' });
    expect(sw).toHaveProperty('disabled', true);
    expect(sw).toHaveProperty('checked', true);
  });
});

describe('TextField', () => {
  it('labels the input and links the hint', () => {
    render(TextField, { label: 'Router IP address', hint: 'Usually 192.168.1.1', value: '192.168.1.1' });
    const input = screen.getByLabelText('Router IP address') as HTMLInputElement;
    expect(input.value).toBe('192.168.1.1');
    expect(input.getAttribute('aria-invalid')).toBeNull();
    expect(document.getElementById(input.getAttribute('aria-describedby')!)?.textContent).toBe(
      'Usually 192.168.1.1',
    );
  });

  it('shows the error in place of the hint and marks the field invalid', () => {
    render(TextField, {
      label: 'Router IP address',
      hint: 'hint',
      error: 'Use an address from 192.168.1.2.',
    });
    const input = screen.getByLabelText('Router IP address');
    expect(input.getAttribute('aria-invalid')).toBe('true');
    expect(screen.queryByText('hint')).toBeNull();
    expect(document.getElementById(input.getAttribute('aria-describedby')!)?.textContent).toBe(
      'Use an address from 192.168.1.2.',
    );
  });

  it('fires input events and shows password strength', async () => {
    const oninput = vi.fn();
    render(TextField, { label: 'Admin password', type: 'password', strength: 3, oninput });
    const input = screen.getByLabelText('Admin password') as HTMLInputElement;
    expect(input.type).toBe('password');
    await fireEvent.input(input, { target: { value: 'maple-harbor-7319' } });
    expect(oninput).toHaveBeenCalled();
    expect(input.value).toBe('maple-harbor-7319');
    expect(screen.getByText('Good')).toBeTruthy();
    expect(input.getAttribute('aria-describedby')).toContain('strength');
  });
});

describe('Select', () => {
  it('is a labelled native select with string and object options', async () => {
    const onchange = vi.fn();
    render(Select, {
      label: 'Channel width',
      options: ['20 MHz', { value: '80', label: '80 MHz' }],
      value: '80',
      hint: 'Wider is faster',
      onchange,
    });
    const select = screen.getByLabelText('Channel width') as HTMLSelectElement;
    expect(select.tagName).toBe('SELECT');
    expect(select.value).toBe('80');
    expect(screen.getAllByRole('option').map((o) => o.textContent)).toEqual(['20 MHz', '80 MHz']);
    await fireEvent.change(select, { target: { value: '20 MHz' } });
    expect(select.value).toBe('20 MHz');
    expect(onchange).toHaveBeenCalledTimes(1);
  });

  it('marks errors', () => {
    render(Select, { label: 'Zone', options: ['lan'], error: 'Pick a zone.' });
    expect(screen.getByLabelText('Zone').getAttribute('aria-invalid')).toBe('true');
    expect(screen.getByText('Pick a zone.')).toBeTruthy();
  });
});

describe('Stepper', () => {
  const steps = ['Welcome', 'Admin password', 'Port roles', 'Internet'];

  it('shows progress and marks the current step', () => {
    render(Stepper, { steps, current: 2 });
    expect(screen.getByRole('navigation', { name: 'Setup progress' })).toBeTruthy();
    expect(screen.getByText('Step 3 of 4')).toBeTruthy();
    const current = screen.getAllByRole('listitem').find((li) => li.getAttribute('aria-current') === 'step');
    expect(current?.textContent).toContain('Port roles');
    expect(screen.getAllByRole('img', { name: 'Done' })).toHaveLength(2);
  });

  it('lets people go back to done steps only', async () => {
    const onSelect = vi.fn();
    render(Stepper, { steps, current: 2, onSelect });
    const buttons = screen.getAllByRole('button');
    expect(buttons.map((b) => b.textContent?.trim())).toEqual(['Welcome', 'Admin password']);
    await fireEvent.click(buttons[1]!);
    expect(onSelect).toHaveBeenCalledWith(1);
  });
});

describe('Modal', () => {
  function setup(props: Record<string, unknown> = {}) {
    const trigger = document.createElement('button');
    trigger.textContent = 'Reboot';
    document.body.appendChild(trigger);
    trigger.focus();
    const result = render(Modal, {
      open: true,
      title: 'Reboot the router?',
      description: 'Everyone loses internet for about a minute.',
      children: html('<p>Body</p>'),
      footer: html('<div><button>Cancel</button><button>Reboot now</button></div>'),
      ...props,
    });
    return { trigger, ...result };
  }

  it('is a labelled modal dialog that takes focus and makes the page inert', () => {
    const { trigger, container } = setup();
    const dialog = screen.getByRole('dialog', { name: 'Reboot the router?' });
    expect(dialog.getAttribute('aria-modal')).toBe('true');
    expect(document.getElementById(dialog.getAttribute('aria-describedby')!)?.textContent).toContain(
      'a minute',
    );
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Close' }));
    expect(trigger.hasAttribute('inert')).toBe(true);
    expect(container.hasAttribute('inert')).toBe(true);
    expect(dialog.closest('[inert]')).toBeNull();
  });

  it('traps Tab inside the dialog', async () => {
    setup();
    const close = screen.getByRole('button', { name: 'Close' });
    const last = screen.getByRole('button', { name: 'Reboot now' });
    last.focus();
    await fireEvent.keyDown(last, { key: 'Tab' });
    expect(document.activeElement).toBe(close);
    await fireEvent.keyDown(close, { key: 'Tab', shiftKey: true });
    expect(document.activeElement).toBe(last);
  });

  it('closes on Esc, restores the page and returns focus to the trigger', async () => {
    const { trigger, container } = setup();
    await fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' });
    flushSync();
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(trigger.hasAttribute('inert')).toBe(false);
    expect(container.hasAttribute('inert')).toBe(false);
    expect(document.activeElement).toBe(trigger);
  });

  it('calls onClose from the close button', async () => {
    const onClose = vi.fn();
    setup({ onClose });
    await fireEvent.click(screen.getByRole('button', { name: 'Close' }));
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('ignores Esc while busy and when not dismissible', async () => {
    const onClose = vi.fn();
    setup({ onClose, busy: true });
    await fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' });
    expect(onClose).not.toHaveBeenCalled();
    cleanup();
    document.body.innerHTML = '';
    setup({ onClose: null });
    expect(screen.queryByRole('button', { name: 'Close' })).toBeNull();
    await fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' });
    expect(screen.getByRole('dialog')).toBeTruthy();
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Cancel' }));
  });
});

describe('Table', () => {
  const rows = [
    { id: 'a', name: 'Pixel 7', ip: '192.168.1.20' },
    { id: 'b', name: 'Living room TV', ip: '192.168.1.31' },
  ];
  const columns = [
    { key: 'name', label: 'Name', sortable: true },
    { key: 'ip', label: 'IP address', mono: true },
  ];

  it('renders headers, cells and sort state', async () => {
    const onSort = vi.fn();
    render(Table, { columns, rows, sortKey: 'name', sortDir: 'desc', onSort, caption: 'Clients' });
    expect(screen.getByRole('table', { name: 'Clients' })).toBeTruthy();
    const header = screen.getByRole('columnheader', { name: /Name/ });
    expect(header.getAttribute('aria-sort')).toBe('descending');
    await fireEvent.click(screen.getByRole('button', { name: /Name/ }));
    expect(onSort).toHaveBeenCalledWith('name');
    expect(screen.getByText('192.168.1.31')).toBeTruthy();
  });
});

describe('PortPanel', () => {
  const ports = [
    { label: '1', role: 'wan' as const, speed: '1 Gbps' },
    { label: '2', role: 'lan' as const, speed: '2.5 Gbps', here: true },
    { label: '3', role: 'off' as const, link: 'down' as const },
  ];

  it('names each port by its whole state and moves with arrow keys', async () => {
    const onSelect = vi.fn();
    render(PortPanel, { ports, onSelect });
    const here = screen.getByRole('button', { name: 'Port 2, LAN, 2.5 Gbps, you are connected here' });
    screen.getByRole('button', { name: 'Port 3, Off, No link' });
    here.focus();
    await fireEvent.keyDown(here, { key: 'ArrowRight' });
    expect(document.activeElement?.textContent).toContain('Port 3');
    await fireEvent.keyDown(document.activeElement!, { key: 'Home' });
    expect(document.activeElement?.textContent).toContain('Port 1');
    await fireEvent.click(here);
    expect(onSelect).toHaveBeenCalledWith(ports[1]);
  });
});

// chart tooltips (#308): opt-in dots and a tooltip per point.
describe('AreaChart tooltips', () => {
  const series = [{ name: 'Latency', values: [10, NaN, 30] }];
  it('without tip: no dots, no slider (other charts unchanged)', () => {
    const { container } = render(AreaChart, { series, label: 'Latency' });
    expect(container.querySelectorAll('.dot')).toHaveLength(0);
    expect(screen.queryByRole('slider')).toBeNull();
  });
  it('with tip: a dot per measured point, arrow keys pick a point and show its lines', async () => {
    const tip = (i: number) => [`point ${i}`, `value ${series[0]!.values[i]}`];
    const { container } = render(AreaChart, { series, label: 'Latency', tip });
    expect(container.querySelectorAll('.dot')).toHaveLength(2);
    const s = screen.getByRole('slider', { name: /^Latency/ });
    await fireEvent.focus(s);
    expect(s.getAttribute('aria-valuetext')).toBe('point 2, value 30');
    expect(container.querySelector('.tip')?.textContent).toContain('value 30');
    await fireEvent.keyDown(s, { key: 'ArrowLeft' });
    await fireEvent.keyDown(s, { key: 'ArrowLeft' });
    expect(s.getAttribute('aria-valuenow')).toBe('0');
    expect(container.querySelector('.tip')?.textContent).toContain('point 0');
    await fireEvent.blur(s);
    expect(container.querySelector('.tip')).toBeNull();
  });
});
