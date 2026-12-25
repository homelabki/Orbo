import { describe, expect, it } from 'vitest';
import type { ParentalDay, UciConfig } from '$api';
import { readNets, removeNetOps, type Configs } from './model';
import { cutsHome, deleteOps, enableOps, readSchedules, scheduleOps } from './schedule';

const ap = (name: string, network: string, ssid: string, more = {}) => ({
  [name]: {
    '.name': name,
    '.type': 'wifi-iface',
    '.anonymous': false,
    mode: 'ap',
    device: 'radio0',
    network,
    ssid,
    ...more,
  },
});
const cfg = (home2 = {}): Configs => ({
  wireless: {
    ...ap('lan_2g', 'lan', 'Home'),
    ...ap('lan_5g', 'lan', 'Home'),
    ...ap('office', 'lan', 'Office', { disabled: '1', ...home2 }),
    ...ap('guest_2g', 'guest', 'Guest'),
  } as UciConfig,
  orbo: {
    wifi_schedule: {
      '.name': 'wifi_schedule',
      '.type': 'wifi_schedule',
      '.anonymous': false,
      iface: ['guest_2g'],
      day: ['mon'],
      start: '22:00',
      stop: '07:00',
    },
  } as UciConfig,
});
const DAILY: ParentalDay[] = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const hours = (ifaces: string[], start: string, stop: string, days = DAILY) => ({
  ifaces,
  start,
  stop,
  days,
  enabled: true,
});

describe('schedule ops', () => {
  it('reads, adds, edits, turns off, deletes', () => {
    const c = cfg();
    const [home] = readNets(c);
    expect(readSchedules(c)).toEqual([
      {
        id: 'wifi_schedule',
        enabled: true,
        ifaces: ['guest_2g'],
        days: ['mon'],
        start: '22:00',
        stop: '07:00',
      },
    ]);
    expect(scheduleOps(c, home!, { days: ['sat', 'sun'], start: '23:00', stop: '06:00' })).toEqual([
      {
        op: 'add',
        config: 'orbo',
        type: 'wifi_schedule',
        name: 'wifi_schedule_2',
        values: { iface: ['lan_2g', 'lan_5g'], day: ['sun', 'sat'], start: '23:00', stop: '06:00' },
      },
    ]);
    expect(enableOps(c, 'wifi_schedule', false)[0]).toMatchObject({ op: 'set', values: { enabled: '0' } });
    expect(deleteOps(c, 'wifi_schedule')).toEqual([
      { op: 'delete', config: 'orbo', section: 'wifi_schedule' },
    ]);
  });

  it('removing a network removes its schedules', () => {
    const c = cfg();
    const guest = readNets(c).find((n) => n.network === 'guest')!;
    expect(removeNetOps(c, guest)).toContainEqual({
      op: 'delete',
      config: 'orbo',
      section: 'wifi_schedule',
    });
  });
});

describe('cutsHome', () => {
  const night = hours(['lan_2g'], '22:00', '07:00');

  it('only when every Home network that is on is off at the same time', () => {
    const one = readNets(cfg());
    expect(cutsHome(one, [hours(['guest_2g'], '22:00', '07:00')], [])).toBe(false);
    expect(cutsHome(one, [night], [])).toBe(true);
    expect(cutsHome(one, [{ ...night, enabled: false }], [])).toBe(false);
    const two = readNets(cfg({ disabled: undefined }));
    expect(cutsHome(two, [night], [])).toBe(false);
    expect(cutsHome(two, [night, hours(['office'], '07:00', '22:00')], [])).toBe(false);
    expect(cutsHome(two, [night, hours(['office'], '06:59', '08:00', ['mon'])], [])).toBe(true);
  });

  it('counts a network that is off by schedule now', () => {
    const c = cfg();
    for (const s of ['lan_2g', 'lan_5g']) c.wireless![s]!.disabled = '1';
    expect(cutsHome(readNets(c), [night], [])).toBe(false);
    expect(cutsHome(readNets(c), [night], ['lan_2g', 'lan_5g'])).toBe(true);
  });
});
