// Speed test controls (#61, #309): Run, or the progress of the run on this line.
import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/svelte';
import type { SpeedtestStatus } from '$api';
import type { SpeedtestRun } from './run.svelte';
import SpeedtestControls from './SpeedtestControls.svelte';

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const status = (s: Partial<SpeedtestStatus>): SpeedtestStatus => ({
  state: 'idle',
  progress: 0,
  server: 'speed.cloudflare.com',
  estimate: { bytes: 1_300_000_000, basis: 'last' },
  ...s,
});
const fake = (s?: SpeedtestStatus): SpeedtestRun => ({
  status: s,
  running: s?.state === 'running',
  starting: false,
  start: vi.fn(async () => {}),
  cancel: vi.fn(async () => {}),
});

describe('SpeedtestControls', () => {
  it('starts a test on its line', async () => {
    const run = fake(status({}));
    render(SpeedtestControls, { run, iface: 'wan2', ariaLabel: 'Run speed test on Cable', uses: true });
    expect(screen.getByText(/uses about 1\.3 GB of data/)).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Run speed test on Cable' }));
    expect(run.start).toHaveBeenCalledWith('wan2');
  });

  it('shows the progress of the run on its line, with Stop', async () => {
    const run = fake(status({ state: 'running', iface: 'wan', phase: 'download', progress: 40 }));
    render(SpeedtestControls, { run, iface: 'wan' });
    expect(screen.getByText('Measuring download…')).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Stop test' }));
    expect(run.cancel).toHaveBeenCalled();
  });

  it('waits while another line is tested, unless every run is its own', () => {
    const run = fake(status({ state: 'running', iface: 'wan', phase: 'latency', progress: 5 }));
    render(SpeedtestControls, { run, iface: 'wan2' });
    expect((screen.getByRole('button', { name: 'Run speed test' }) as HTMLButtonElement).disabled).toBe(true);
    cleanup();
    render(SpeedtestControls, { run, iface: 'wan2', anyLine: true });
    expect(screen.getByRole('button', { name: 'Stop test' })).toBeTruthy();
  });

  it('says when the last run on its line failed', () => {
    render(SpeedtestControls, { run: fake(status({ state: 'failed', iface: 'wan' })), iface: 'wan' });
    expect(screen.getByRole('alert').textContent).toMatch(/did not finish/);
  });
});
