// Lights (#400): the mock follows the router's rules, and the card is only there with LEDs.
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ok, unwrap, type LedsStatus } from '$api';
import { backend, resetDemo } from '../../mock/backend';
import * as mock from '../../mock/leds';
import LedsCard from './LedsCard.svelte';
import { provider } from './search';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
});
afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  document.body.innerHTML = '';
});

const base = async (): Promise<LedsStatus> => unwrap(await backend.leds.status());

describe('mock', () => {
  it('off at night across midnight, in Paris time', () => {
    const s: mock.MockLeds = {};
    const at = (iso: string) => mock.status(s, Date.parse(iso)).dark;
    expect(at('2026-12-30T22:00:00Z')).toBe(false);
    expect(mock.set(s, { mode: 'schedule', start: '22:00', stop: '07:00' })).toBeNull();
    expect(['20:59', '21:00', '23:30', '05:59', '06:00'].map((h) => at(`2026-12-30T${h}:00Z`))).toEqual([
      false,
      true,
      true,
      true,
      false,
    ]);
    expect(mock.set(s, { mode: 'schedule', start: '08:00', stop: '08:00' })).toEqual({ stop: 'bad-value' });
  });

  it('blinks for a minute, or until stopped', async () => {
    expect(unwrap(await backend.leds.blink(false)).blink).toBe(60);
    expect(unwrap(await backend.leds.blink(true)).blink).toBe(0);
  });
});

describe('card', () => {
  it('nothing without a LED, neither in the search', async () => {
    const none = vi.spyOn(backend.leds, 'status').mockResolvedValue(ok({ ...(await base()), count: 0 }));
    const { container } = render(LedsCard);
    await waitFor(() => expect(none).toHaveBeenCalled());
    await Promise.resolve();
    expect(container.textContent).toBe('');
    expect(await provider!()).toEqual([]);
    none.mockRestore();
    expect((await provider!()).map((e) => e.field)).toEqual(['lights']);
  });

  it('saves the hours, not two equal ones', async () => {
    render(LedsCard);
    await fireEvent.click(await screen.findByRole('radio', { name: 'Off at night' }));
    const save = screen.getByRole<HTMLButtonElement>('button', { name: 'Save' });
    await fireEvent.input(screen.getByLabelText('Back on at'), { target: { value: '22:00' } });
    expect(save.disabled).toBe(true);
    await fireEvent.input(screen.getByLabelText('Back on at'), { target: { value: '06:30' } });
    await fireEvent.click(save);
    await waitFor(async () => expect(await base()).toMatchObject({ mode: 'schedule', stop: '06:30' }));
  });

  it('says what it cannot do', async () => {
    vi.spyOn(backend.leds, 'status').mockResolvedValue(
      ok({ ...(await base()), mode: 'schedule', clock: false, dark: true, due: true, lit: ['green:lan-1'] }),
    );
    render(LedsCard);
    expect(await screen.findByText(/has not received the time/)).toBeTruthy();
    expect(screen.getByText('Lights that may still be on: 1')).toBeTruthy();
    expect(screen.getByText('green:lan-1')).toBeTruthy();
  });
});
