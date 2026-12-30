// Notifications (#253): the form's changes (secrets only when typed or removed), the demo's
// orbo.notify (same checks and field codes as the router, secrets never answered), and the screen:
// saving, field errors, "Send a test" saving first, the e-mail install card.
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { unwrap, type NotifySettings } from '$api';
import { features } from '$lib/states/features.svelte';
import { backend, resetDemo } from '../../mock/backend';
import {
  changesOf,
  fieldError,
  formOf,
  hasChanges,
  inQuiet,
  outcomeText,
  secretSet,
  testOutcome,
} from './model';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  await features.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const get = async (): Promise<NotifySettings> => unwrap(await backend.notify.get());

describe('notifications model', () => {
  it('a fresh form has no changes, and secrets start empty', async () => {
    const s = await get();
    const f = formOf(s);
    expect(changesOf(s, f, 'en')).toEqual({});
    expect(f.ntfy.topic).toBe('');
    expect(secretSet(s, f, 'ntfy.topic')).toBe(true);
    expect(secretSet(s, f, 'ntfy.token')).toBe(false);
  });

  it('sends only what changed; a secret when typed, "" when removed; lang with other changes', async () => {
    const s = await get();
    const f = formOf(s);
    f.events.update = false;
    f.quiet.start = '23:00';
    f.rate_limit = '3';
    f.ntfy.token = ' tk_new ';
    f.email.password = ' with spaces ';
    f.clear['ntfy.topic'] = true;
    expect(changesOf(s, f, 'fr')).toEqual({
      events: { update: false },
      quiet: { start: '23:00' },
      rate_limit: 3,
      channels: { ntfy: { topic: '', token: 'tk_new' }, email: { password: ' with spaces ' } },
      lang: 'fr',
    });
    expect(hasChanges(changesOf(s, formOf(s), 'fr'))).toBe(false);
  });

  it('explains field errors and outcomes', () => {
    expect(
      fieldError(
        { kind: 'invalid', message: '', fields: { 'channels.ntfy.topic': 'required' } },
        'channels.ntfy.topic',
      ),
    ).toMatch(/Required/);
    expect(fieldError(null, 'x')).toBeUndefined();
    expect(outcomeText('auth', 'telegram')).toMatch(/bot token/);
    expect(outcomeText('network', 'ntfy')).toMatch(/could not reach/);
    expect(outcomeText('ok', 'email')).toBe('Delivered');
    expect(testOutcome({ kind: 'invalid', message: '', fields: { channel: 'required' } })).toBe('setup');
    expect(testOutcome({ kind: 'not-found', message: '', fields: { package: 'not-found' } })).toBe('package');
    expect(testOutcome({ kind: 'unknown', message: '', fields: { channel: 'tls' } })).toBe('tls');
  });
});

describe('demo orbo.notify', () => {
  it('never answers a secret', async () => {
    unwrap(
      await backend.notify.set({
        channels: { telegram: { token: '123456:ABCDEFGHIJKLMNOPQRSTUVWXYZabc', chat_id: '42' } },
      }),
    );
    const text = JSON.stringify(await get());
    expect(text).not.toContain('maple-harbor-alerts');
    expect(text).not.toContain('ABCDEFGHIJ');
    expect((await get()).channels.telegram).toEqual({
      enabled: false,
      chat_id: '42',
      token_set: true,
      ready: true,
    });
  });

  it('checks like the router', async () => {
    const r = await backend.notify.set({
      rate_limit: 0,
      channels: {
        telegram: { enabled: true },
        email: { enabled: true, host: 'smtp.example.org', from: 'a@example.org', to: 'b@example.org' },
      },
    });
    expect(r.ok).toBe(false);
    if (!r.ok)
      expect(r.error.fields).toEqual({
        rate_limit: 'out-of-range',
        'channels.telegram.token': 'required',
        'channels.telegram.chat_id': 'required',
        'channels.email.enabled': 'not-found',
      });
    const q = await backend.notify.set({ quiet: { start: '07:00', end: '07:00' } });
    expect(!q.ok && q.error.fields).toEqual({ 'quiet.end': 'bad-value' });
  });

  it('tests a complete channel; a Telegram token ending in 0000 is refused', async () => {
    expect(unwrap(await backend.notify.test('ntfy'))).toEqual({ sent: true, channel: 'ntfy' });
    const none = await backend.notify.test('telegram');
    expect(!none.ok && none.error.fields).toEqual({ channel: 'required' });
    unwrap(
      await backend.notify.set({
        channels: { telegram: { token: '123456:ABCDEFGHIJKLMNOPQRSTUVWX0000', chat_id: '42' } },
      }),
    );
    const bad = await backend.notify.test('telegram');
    expect(!bad.ok && bad.error.fields).toEqual({ channel: 'auth' });
    expect((await get()).last?.channels).toEqual({ telegram: 'auth' });
    const mail = await backend.notify.test('email');
    expect(!mail.ok && mail.error.kind).toBe('invalid');
  });
});

describe('Notifications screen', () => {
  it('shows the demo settings, a saved topic as "Saved", and the e-mail install card', async () => {
    render(Page);
    expect((await screen.findByLabelText<HTMLInputElement>('Send notifications')).checked).toBe(true);
    const topic = screen.getByLabelText<HTMLInputElement>('Topic');
    expect([topic.value, topic.placeholder]).toEqual(['', 'Saved']);
    expect(screen.getByTestId('notify-status').textContent).toMatch(/Last notification sent/);
    expect(await screen.findAllByText(/E-mail notifications/)).not.toHaveLength(0);
  });

  it('saves a change and refuses an incomplete Telegram with field errors', async () => {
    render(Page);
    const save = await screen.findByRole<HTMLButtonElement>('button', { name: 'Save' });
    expect(save.disabled).toBe(true);
    await fireEvent.click(screen.getByLabelText('Send with Telegram'));
    expect(save.disabled).toBe(false);
    await fireEvent.click(save);
    expect(await screen.findAllByText('Required to turn this on.')).toHaveLength(2);
    await fireEvent.input(screen.getByLabelText('Bot token'), {
      target: { value: '123456:ABCDEFGHIJKLMNOPQRSTUVWXYZabc' },
    });
    await fireEvent.input(screen.getByLabelText('Chat ID'), { target: { value: '42' } });
    await fireEvent.click(save);
    await waitFor(async () =>
      expect((await get()).channels.telegram).toMatchObject({ enabled: true, token_set: true }),
    );
    expect(screen.getByLabelText<HTMLInputElement>('Bot token').value).toBe('');
  });

  it('"Send a test" saves pending changes first', async () => {
    render(Page);
    const topic = await screen.findByLabelText('Topic');
    await fireEvent.input(topic, { target: { value: 'my-new-topic' } });
    const buttons = screen.getAllByRole('button', { name: 'Send a test' });
    await fireEvent.click(buttons[0]!);
    await waitFor(async () =>
      expect((await get()).last).toMatchObject({ test: true, channels: { ntfy: 'ok' } }),
    );
    expect(unwrap(await backend.notify.get()).channels.ntfy.topic_set).toBe(true);
    expect((backend.demo.state().notify as { ntfy: { topic: string } }).ntfy.topic).toBe('my-new-topic');
  });
});

describe('weekly summary (#398)', () => {
  it('is off by default; its changes, checks and quiet hours', async () => {
    const s = await get();
    expect(s.weekly).toEqual({ enabled: false, day: 'mon', time: '09:00' });
    const f = formOf(s);
    f.weekly.enabled = true;
    f.weekly.day = 'sun';
    expect(changesOf(s, f)).toEqual({ weekly: { enabled: true, day: 'sun' } });
    const bad = await backend.notify.set({ weekly: { time: '25:00' } });
    expect(!bad.ok && bad.error.fields).toEqual({ 'weekly.time': 'bad-value' });
    const q = { enabled: true, start: '22:00', end: '07:00' };
    expect([inQuiet(q, '23:00'), inQuiet(q, '07:00'), inQuiet({ ...q, enabled: false }, '23:00')]).toEqual([
      true,
      false,
      false,
    ]);
  });

  it('previews the message and sends the same one', async () => {
    render(Page);
    await fireEvent.click(await screen.findByLabelText('Send a weekly summary'));
    expect(screen.getByLabelText<HTMLSelectElement>('Day').selectedOptions[0]!.textContent).toMatch(/Monday/);
    await fireEvent.click(screen.getByRole('button', { name: 'Preview' }));
    const shown = (await screen.findByTestId('weekly-message')).textContent;
    expect(shown).toContain('Weekly summary');
    expect(shown).toContain('Top devices\n- Living Room TV');
    expect((await get()).weekly.enabled).toBe(true);
    await fireEvent.click(screen.getByRole('button', { name: 'Send it now' }));
    await waitFor(async () =>
      expect((await get()).last).toMatchObject({ test: true, channels: { ntfy: 'ok' } }),
    );
    expect(screen.getByTestId('weekly-message').textContent).toBe(shown);
  });
});
