import { describe, expect, it } from 'vitest';
import type { ParentalStatus, UciConfig } from '$api';
import { blocks, dayRange, headline, known, local, parse, timelineText, uciText, when } from './model';

const sec = (type: string, name: string, i: number, o: Record<string, string | string[]>) => ({
  '.type': type,
  '.name': name,
  '.anonymous': false,
  '.index': i,
  ...o,
});

const RAW: UciConfig = {
  kids: sec('group', 'kids', 0, {
    name: 'Kids',
    mac: ['3c:22:fb:90:11:ae', '54-E1-AD-6F-03-77'],
    filter: 'adult',
  }),
  kids_school: sec('schedule', 'kids_school', 1, {
    group: 'kids',
    name: 'School nights',
    day: ['sun', 'mon', 'tue', 'wed', 'thu'],
    start: '21:00',
    stop: '07:00',
  }),
  kids_weekend: sec('schedule', 'kids_weekend', 2, {
    group: 'kids',
    name: 'Weekends',
    day: ['fri', 'sat'],
    start: '23:00',
    stop: '08:00',
  }),
  orphan: sec('schedule', 'orphan', 3, {
    group: 'gone',
    name: 'x',
    day: 'mon',
    start: '10:00',
    stop: '11:00',
  }),
  dev_60d2627a13c4: sec('device', 'dev_60d2627a13c4', 4, {
    mac: '60:d2:62:7a:13:c4',
    name: 'Old tablet',
    paused: '1',
  }),
};

// Sun 22 Nov 2026, 14:02 in Paris (13:02 UTC).
const NOW = Date.UTC(2026, 10, 22, 13, 2) / 1000;
const PARIS = 'Europe/Paris';

describe('parental model', () => {
  it('parses the caller view', () => {
    const m = parse(RAW);
    expect(m.groups).toEqual([
      {
        id: 'kids',
        name: 'Kids',
        enabled: true,
        macs: ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77'],
        filter: 'adult',
        paused: false,
      },
    ]);
    expect(m.schedules.map((s) => s.id)).toEqual(['kids_school', 'kids_weekend']);
    expect(m.devices).toEqual([
      { id: 'dev_60d2627a13c4', mac: '60:D2:62:7A:13:C4', name: 'Old tablet', paused: true },
    ]);
  });

  it('formats day ranges', () => {
    expect(dayRange(['sun', 'mon', 'tue', 'wed', 'thu'])).toBe('Sun–Thu');
    expect(dayRange(['fri', 'sat'])).toBe('Fri–Sat');
    expect(dayRange(['fri', 'sat', 'sun'])).toBe('Fri–Sun');
    expect(dayRange(['mon', 'wed', 'fri'])).toBe('Mon, Wed, Fri');
    expect(dayRange(['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'])).toBe('Every day');
  });

  it('builds the week timeline with overnight spill', () => {
    const d = blocks(parse(RAW).schedules);
    // Sunday: until 08:00 (Saturday's weekend night), 21:00 onwards.
    expect(d[0]).toEqual([
      { from: 0, to: 480, label: 'until 08:00', end: true },
      { from: 1260, to: 1440, label: '21:00', end: false },
    ]);
    // Friday: until 07:00 (Thursday school night), 23:00 onwards.
    expect(d[5]!.map((b) => [b.from, b.to])).toEqual([
      [0, 420],
      [1380, 1440],
    ]);
    expect(timelineText(d)).toMatch(/^Weekly schedule: offline Monday 00:00–07:00 and 21:00–24:00; /);
    expect(blocks([])).toEqual([[], [], [], [], [], [], []]);
  });

  it('reads times in the router zone', () => {
    expect(local(NOW, PARIS)).toEqual({ day: 0, minute: 14 * 60 + 2, date: '2026-11-22' });
    expect(when(NOW + 6 * 3600 + 58 * 60, NOW, PARIS)).toBe('tonight at 21:00');
    expect(when(NOW + 3600, NOW, PARIS)).toBe('today at 15:02');
    expect(when(NOW + 17 * 3600 + 58 * 60, NOW, PARIS)).toBe('tomorrow at 08:00');
    expect(when(NOW + 3 * 86400, NOW, PARIS)).toBe('on Wednesday at 14:02');
    expect(local(NOW, 'Not/AZone').minute).toBeTypeOf('number');
  });

  it('writes the headline for the first group', () => {
    const m = parse(RAW);
    const status = {
      now: NOW,
      groups: [{ id: 'kids', state: { blocked: false, next_pause: NOW + 6 * 3600 + 58 * 60 } }],
      blocked: [],
    } as unknown as ParentalStatus;
    expect(headline(m.groups, status, m, PARIS)).toEqual({
      title: 'Kids are online. Next pause tonight at 21:00.',
      tone: 'success',
      badge: 'Online',
    });
    status.groups[0]!.state = { blocked: true, reason: 'pause', until: NOW + 3600 };
    expect(headline(m.groups, status, m, PARIS).title).toBe('Kids are paused until today at 15:02.');
    status.groups[0]!.state = { blocked: true, reason: 'schedule', schedule: 'kids_school' };
    expect(headline(m.groups, status, m, PARIS).title).toBe('Kids are offline for School nights.');
    expect(headline([], status, m).badge).toBe('No groups');
    expect(headline(m.groups, undefined, m).badge).toBe('Not applied yet');
  });

  it('names devices from leases, hints and the config', () => {
    const m = parse(RAW);
    const k = known(
      [{ macaddr: '3c:22:fb:90:11:ae', hostname: 'Kids-iPad', ipaddr: '192.168.1.57', expires: 100 }],
      { 'A8:5C:2C:71:0B:9E': { name: 'Sams-iPhone', ipaddrs: ['192.168.1.64'] } },
      m,
    );
    expect(k.get('3C:22:FB:90:11:AE')).toEqual({
      mac: '3C:22:FB:90:11:AE',
      name: 'Kids-iPad',
      ip: '192.168.1.57',
      online: true,
    });
    expect(k.get('A8:5C:2C:71:0B:9E')?.online).toBe(false);
    expect(k.get('60:D2:62:7A:13:C4')?.name).toBe('Old tablet');
    expect(k.get('54:E1:AD:6F:03:77')?.name).toBe('54:E1:AD:6F:03:77');
  });

  it('prints the config like uci export', () => {
    expect(uciText({ kids: RAW.kids! })).toBe(
      "config group 'kids'\n\toption name 'Kids'\n\tlist mac '3c:22:fb:90:11:ae'\n\tlist mac '54-E1-AD-6F-03-77'\n\toption filter 'adult'",
    );
  });
});
