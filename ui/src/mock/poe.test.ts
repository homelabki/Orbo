// PoE (#402) in the mock: the demo switch, the questions, off through safe apply, restart.
import { afterEach, beforeEach, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';

let clock: ManualClock;
let b: MockBackend;
const login = async () => unwrap(await b.session.login('root', 'anything'));
const status = async () => unwrap(await b.poe.status());
const port = async (d: string) => (await status()).ports![d];

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  await login();
  b.demo.switchScenario({ ports: 28 });
  await login();
});
afterEach(() => b.demo.reset());

it('is only there on the demo switch', async () => {
  const s = await status();
  expect(s).toMatchObject({ available: true, used: 23.3, budget: 370 });
  expect(Object.keys(s.ports!)).toHaveLength(24);
  expect(s.ports!.lan2).toEqual({ enabled: true, state: 'on', watts: 9.4 });
  b.demo.reset();
  await login();
  expect(await status()).toEqual({ available: false });
});

it('asks before cutting the port of the main router or of this browser', async () => {
  const cut = await b.poe.setPort('lan1', false, false);
  expect(cut).toMatchObject({ ok: false, error: { kind: 'invalid', fields: { port: 'uplink-port' } } });
  expect(await b.poe.restart('lan3', false)).toMatchObject({
    ok: false,
    error: { fields: { port: 'request-port' } },
  });
  expect(await b.poe.setPort('lan28', false, true)).toMatchObject({ error: { kind: 'not-found' } });
  expect((await b.poe.restart('lan3', true)).ok).toBe(true);
});

it('turns a port off through safe apply, back on without Keep', async () => {
  expect(unwrap(await b.poe.setPort('lan12', false, false)).state).toBe('staged');
  expect(await port('lan12')).toMatchObject({ enabled: false, state: 'on' });
  unwrap(await b.apply.apply());
  clock.advance(6000);
  expect(await port('lan12')).toMatchObject({ enabled: false, state: 'off', watts: 0 });
  clock.advance(70_000);
  await b.apply.status();
  expect((await port('lan12'))!.state).toBe('on');
});

it('restarts a device: off, then on by itself', async () => {
  expect(unwrap(await b.poe.restart('lan2', false)).ports!.lan2).toMatchObject({
    state: 'off',
    restarting: true,
  });
  expect(await b.poe.restart('lan2', false)).toMatchObject({ error: { kind: 'conflict' } });
  clock.advance(15_000);
  expect(await port('lan2')).toEqual({ enabled: true, state: 'on', watts: 9.4 });
});
