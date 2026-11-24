// parental (#58): orbo.parental in the mock backend, following router/lib/orbo/parental.uc.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { PARENTAL } from './fixtures';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock(); // Sunday 22 Nov 2026, 14:02 Paris
  b = createMockBackend({ clock });
  await login();
});

const login = async () => unwrap(await b.session.login('root', 'anything'));

const now = () => Math.floor(clock.now() / 1000);
/** Unix seconds of today (Sunday 22 Nov 2026) at hh:mm Paris (UTC+1). */
const paris = (day: number, hh: number, mm = 0) => Date.UTC(2026, 10, 22 + day, hh - 1, mm) / 1000;

async function applyAndKeep() {
  unwrap(await b.apply.apply());
  clock.advance(6_000);
  unwrap(await b.apply.status());
  unwrap(await b.apply.keep());
}

describe('orbo.parental (mock)', () => {
  it('shows the demo home: Kids online, next pause 21:00, Old tablet paused', async () => {
    const s = unwrap(await b.parental.status());
    const kids = s.groups[0]!;
    expect(kids).toMatchObject({ id: 'kids', name: PARENTAL.group, macs: PARENTAL.devices, filter: 'adult' });
    expect(kids.state).toEqual({ blocked: false, next_pause: paris(0, 21) });
    expect(kids.schedules.map((x) => [x.name, x.days.join(','), x.start, x.stop])).toEqual([
      ['School nights', 'sun,mon,tue,wed,thu', '21:00', '07:00'],
      ['Weekends', 'fri,sat', '23:00', '08:00'],
    ]);
    expect(s.devices).toEqual([
      {
        mac: '60:D2:62:7A:13:C4',
        name: 'Old tablet',
        paused: true,
        groups: [],
        state: { blocked: true, reason: 'pause' },
      },
    ]);
    expect(s.blocked).toEqual(['60:D2:62:7A:13:C4']);
    expect(s.dns).toEqual([
      { group: 'kids', tag: 'orbo_parental_kids', filter: 'adult', macs: PARENTAL.devices },
    ]);
    expect(s.cron).toBe(4);
  });

  it('follows the schedule over the night', async () => {
    clock.set(paris(0, 21, 30) * 1000);
    await login();
    let kids = unwrap(await b.parental.status()).groups[0]!;
    expect(kids.state).toMatchObject({
      blocked: true,
      reason: 'schedule',
      schedule: 'kids_school',
      until: paris(1, 7),
    });
    clock.set(paris(1, 7, 0) * 1000);
    await login();
    kids = unwrap(await b.parental.status()).groups[0]!;
    expect(kids.state.blocked).toBe(false);
  });

  it('pauses for an hour through safe apply, then the pause expires', async () => {
    const st = unwrap(await b.parental.pause({ group: 'kids', minutes: 60 }));
    expect(st.state).toBe('staged');
    expect(unwrap(await b.apply.diff()).every((c) => c.label === 'Pause Kids')).toBe(true);
    expect(unwrap(await b.parental.status()).groups[0]!.state.blocked).toBe(false);
    await applyAndKeep();
    const t = now();
    let s = unwrap(await b.parental.status());
    expect(s.groups[0]!.state).toMatchObject({ blocked: true, reason: 'pause' });
    expect(s.groups[0]!.state.until).toBeGreaterThan(t + 3500);
    expect(s.blocked).toEqual([...PARENTAL.devices, '60:D2:62:7A:13:C4'].sort());
    clock.advance(3600_000);
    await login();
    s = unwrap(await b.parental.status());
    expect(s.groups[0]!.state.blocked).toBe(false);
  });

  it('resumes a device and manages groups and schedules', async () => {
    unwrap(await b.parental.resume({ mac: '60:d2:62:7a:13:c4' }));
    unwrap(await b.parental.setGroup({ name: 'Teens', macs: ['aa:bb:cc:dd:ee:ff'] }));
    unwrap(
      await b.parental.setSchedule({
        group: 'teens',
        name: 'Late',
        days: ['fri'],
        start: '23:30',
        stop: '01:00',
      }),
    );
    await applyAndKeep();
    const s = unwrap(await b.parental.status());
    expect(s.devices).toEqual([]);
    expect(s.groups.map((g) => g.id)).toEqual(['kids', 'teens']);
    expect(s.groups[1]!.schedules[0]).toMatchObject({ id: 'teens_late', start: '23:30', stop: '01:00' });
    unwrap(await b.parental.deleteGroup('teens'));
    await applyAndKeep();
    expect(unwrap(await b.parental.status()).groups.map((g) => g.id)).toEqual(['kids']);
  });

  it('validates like the router and stages nothing on error', async () => {
    let r = await b.parental.setGroup({ name: '', macs: ['nope'] });
    expect(!r.ok && r.error.fields).toEqual({ 'group.name': 'required', 'group.macs.0': 'bad-value' });
    r = await b.parental.pause({ group: 'ghosts' });
    expect(!r.ok && r.error.fields).toEqual({ group: 'not-found' });
    r = await b.parental.pause({ group: 'kids', minutes: 99_999 });
    expect(!r.ok && r.error.fields).toEqual({ minutes: 'out-of-range' });
    r = await b.parental.setSchedule({ group: 'kids', name: 'x', days: [], start: '25:00', stop: '07:00' });
    expect(!r.ok && r.error.fields).toEqual({ 'schedule.days': 'required', 'schedule.start': 'bad-value' });
    expect(unwrap(await b.apply.diff())).toEqual([]);
  });
});
