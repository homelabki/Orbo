import { beforeEach, describe, expect, it } from 'vitest';
import { createMockBackend, type MockBackend } from '../mock/backend';
import { boot, checkSession, logout, routerHint, session, shortModel, signedIn } from './session.svelte';

let b: MockBackend;

beforeEach(() => {
  localStorage.clear();
  b = createMockBackend();
  session.phase = 'boot';
  session.reason = null;
  session.board = null;
});

describe('session', () => {
  it('boots to login without a session, then into the app after signing in', async () => {
    await boot(b);
    expect(session.phase).toBe('login');
    expect((await b.session.login('root', 'demo')).ok).toBe(true);
    await signedIn();
    expect(session.phase).toBe('app');
    expect(session.board?.hostname).toBe('orbo-home');
    expect(routerHint()).toEqual({ hostname: 'orbo-home', model: 'Orbo Demo AX3000', release: '25.12.0' });
  });

  it('resumes a stored session on boot', async () => {
    await b.session.login('root', 'demo');
    await boot(b);
    expect(session.phase).toBe('app');
  });

  it('returns to login with a reason when the session expires', async () => {
    await b.session.login('root', 'demo');
    await boot(b);
    b.demo.expireSession();
    await checkSession();
    expect(session.phase).toBe('login');
    expect(session.reason).toBe('expired');
  });

  it('logs out', async () => {
    await b.session.login('root', 'demo');
    await boot(b);
    await logout();
    expect(session).toMatchObject({ phase: 'login', reason: 'signed-out' });
    expect(await b.session.resume()).toEqual({ ok: true, data: false });
  });
});

describe('shortModel', () => {
  it('keeps the model number', () => {
    expect(shortModel('Orbo Demo AX3000')).toBe('AX3000');
    expect(shortModel('Netgear RBS350')).toBe('RBS350');
    expect(shortModel('QEMU Standard PC')).toBe('QEMU Standard PC');
    expect(shortModel(undefined)).toBe('');
  });
});
