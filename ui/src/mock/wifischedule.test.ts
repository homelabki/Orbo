// wi-fi schedules (#360): `orbo.wifischedule` in the mock.
import { beforeEach, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';

let clock: ManualClock;
let b: MockBackend;

const guest = async () => {
  const st = unwrap(await b.wifiSchedule.status());
  const w = unwrap(await b.uci.get('wireless'));
  const n = st.networks[0]!;
  return { ...n, disabled: n.ifaces.map((i) => w[i]!.disabled === '1') };
};

beforeEach(async () => {
  clock = manualClock(Date.parse('2026-12-09T12:00:00+01:00'));
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything', { timeout: 86_400 } as never));
  const w = unwrap(await b.uci.get('wireless'));
  const iface = Object.values(w).find((s) => s.network === 'guest' && s.mode === 'ap')!['.name'];
  const day = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
  unwrap(
    await b.apply.stage([
      {
        op: 'add',
        config: 'orbo',
        type: 'wifi_schedule',
        name: 'night',
        values: { iface: [iface], day, start: '22:00', stop: '07:00' },
      },
    ]),
  );
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
});

const go = async (iso: string) => {
  clock.advance(Date.parse(iso) - b.demo.now());
  await b.session.login('root', 'anything');
};

it('is off at night and on in the morning', async () => {
  expect(await guest()).toMatchObject({ off: false, next: Date.parse('2026-12-09T22:00:00+01:00') / 1000 });
  await go('2026-12-09T22:01:00+01:00');
  const n = await guest();
  expect(n).toMatchObject({ off: true, end: Date.parse('2026-12-10T07:00:00+01:00') / 1000 });
  expect((await guest()).disabled).not.toContain(false);
  await go('2026-12-10T07:00:00+01:00');
  await guest();
  expect((await guest()).disabled).not.toContain(true);
});

it('stays on until tomorrow when asked, or when turned on by hand', async () => {
  await go('2026-12-09T22:01:00+01:00');
  const n = await guest();
  const morning = Date.parse('2026-12-10T07:00:00+01:00') / 1000;
  expect(unwrap(await b.wifiSchedule.override(n.ifaces[0]!, true)).networks[0]).toMatchObject({
    off: false,
    skipped: morning,
  });
  expect(unwrap(await b.wifiSchedule.override(n.ifaces[0]!, false)).networks[0]!.off).toBe(true);
  unwrap(
    await b.apply.stage(
      n.ifaces.map((section) => ({
        op: 'set' as const,
        config: 'wireless',
        section,
        values: { disabled: '' },
      })),
    ),
  );
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
  expect(await guest()).toMatchObject({ off: false, skipped: morning });
});

it('refuses a network without a schedule', async () => {
  const r = await b.wifiSchedule.override('nope', true);
  expect(r.ok ? null : r.error).toMatchObject({ kind: 'not-found', fields: { iface: 'not-found' } });
});

it('leaves a guest access (#359) on, and a guest Wi-Fi off once it expired', async () => {
  await go('2026-12-09T21:00:00+01:00');
  unwrap(await b.guestPass.start({ hours: 2, end: 'off' }));
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
  await go('2026-12-09T22:01:00+01:00');
  expect(await guest()).toMatchObject({ off: false, pass: true, active: true });
  await go('2026-12-09T23:05:00+01:00');
  unwrap(await b.guestPass.status());
  await guest();
  await go('2026-12-10T07:01:00+01:00');
  await guest();
  expect((await guest()).disabled).not.toContain(false);
});
