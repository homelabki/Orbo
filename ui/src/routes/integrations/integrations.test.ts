// Settings › Integrations (#258): the Home Assistant form's checks and what it sends, and the demo backend.
import { describe, expect, it } from 'vitest';
import type { HomeAssistantStatus } from '$api';
import { createMockBackend, INSTALL_MS } from '../../mock/backend';
import { manualClock } from '../../mock/clock';
import { clientNeeded, formErrors, formFrom, haState, portFor, toInput } from './model';

const STATUS: HomeAssistantStatus = {
  settings: {
    enabled: false,
    host: '',
    port: 1883,
    username: '',
    tls: false,
    tls_insecure: false,
    prefix: 'homeassistant',
    interval: 60,
    trackers: 'named',
    commands: false,
    node_id: '',
  },
  password_set: true,
  ca_set: false,
  client: 'nossl',
  listening: false,
};

describe('Home Assistant form', () => {
  it('needs a broker only when turned on, and checks every field like the router', () => {
    const f = formFrom(STATUS);
    expect(formErrors(f)).toEqual({});
    expect(formErrors({ ...f, enabled: true })).toEqual({ host: 'required' });
    expect(
      formErrors({
        ...f,
        host: 'bad host',
        port: '0',
        username: 'a b',
        prefix: 'x/#',
        ca: 'junk',
        caTouched: true,
      }),
    ).toEqual({
      host: 'bad-value',
      port: 'out-of-range',
      username: 'bad-value',
      prefix: 'bad-value',
      ca: 'bad-value',
    });
    expect(formErrors({ ...f, host: 'fd00::10' })).toEqual({});
  });

  it('sends the password only when typed and the CA only when edited', () => {
    const f = { ...formFrom(STATUS), enabled: true, host: ' ha.lan ' };
    expect(toInput(f)).not.toHaveProperty('password');
    expect(toInput(f)).not.toHaveProperty('ca');
    expect(toInput(f).host).toBe('ha.lan');
    expect(toInput({ ...f, password: 'p' }).password).toBe('p');
    expect(toInput({ ...f, ca: '', caTouched: true }).ca).toBe('');
    expect(toInput({ ...f, tls: true, checkName: false }).tls_insecure).toBe(true);
    expect(toInput({ ...f, tls: false, checkName: false }).tls_insecure).toBe(false);
  });

  it('asks for the right client and follows the default port', () => {
    expect(clientNeeded(false, null)).toBe('mqtt');
    expect(clientNeeded(true, 'nossl')).toBe('mqtt_tls');
    expect(clientNeeded(true, 'ssl')).toBeNull();
    expect(clientNeeded(false, 'ssl')).toBeNull();
    expect(portFor(true, '1883')).toBe('8883');
    expect(portFor(false, '8883')).toBe('1883');
    expect(portFor(true, '1884')).toBe('1884');
  });

  it('says off, waiting, ok or the last error', () => {
    expect(haState(STATUS).kind).toBe('off');
    const on = { ...STATUS, settings: { ...STATUS.settings, enabled: true } };
    expect(haState(on).kind).toBe('waiting');
    expect(haState({ ...on, last: { at: 10, ok: true, published: 9 } })).toEqual({ kind: 'ok', at: 9 });
    expect(haState({ ...on, last: { at: 10, ok: false, error: 'auth' } })).toEqual({
      kind: 'error',
      error: 'auth',
      at: 10,
    });
  });
});

describe('demo backend', () => {
  it('saves the settings, never returns the password, tests the broker', async () => {
    const clock = manualClock();
    const b = createMockBackend({ clock });
    await b.session.login('root', 'demo');
    const s0 = await b.homeassistant.status();
    expect(s0.ok && s0.data.client).toBeNull();
    const t0 = await b.homeassistant.test({ host: 'ha.lan' });
    expect(t0.ok && t0.data).toEqual({ ok: false, error: 'not-installed' });

    const job = await b.features.install('mqtt');
    clock.advance(INSTALL_MS + 1);
    if (job.ok) await b.features.job(job.data.id);
    const bad = await b.homeassistant.configure({ enabled: true });
    expect(!bad.ok && bad.error.fields).toEqual({ host: 'required' });

    const r = await b.homeassistant.configure({
      enabled: true,
      host: 'ha.lan',
      username: 'orbo',
      password: 'secret',
    });
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.data.password_set).toBe(true);
    expect(r.data.settings.node_id).toMatch(/^orbo_/);
    expect(JSON.stringify(r.data)).not.toContain('secret');

    const t1 = await b.homeassistant.test({ password: 'wrong' });
    expect(t1.ok && t1.data.error).toBe('auth');
    const t2 = await b.homeassistant.test({});
    expect(t2.ok && t2.data).toEqual({ ok: true });
    const tls = await b.homeassistant.configure({ tls: true });
    expect(!tls.ok && tls.error.fields).toEqual({ tls: 'needs-ssl' });
  });
});
