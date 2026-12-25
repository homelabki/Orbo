// "Why isn't it working?" for one device (#357).
import { describe, expect, it } from 'vitest';
import type { Client, ParentalStatus } from '$api';
import { diagnose } from './diagnose';

const MAC = '3C:22:FB:90:11:AE';
const NOW = 1_795_350_000;
const client = (x: Partial<Client> = {}) =>
  ({
    mac: MAC,
    name: 'Kids iPad',
    online: true,
    ipv4: '192.168.1.57',
    blocked: false,
    connection: { type: 'wifi', signal: -60 },
    ...x,
  }) as Client;
const parental = (blocked: boolean, state: object) =>
  ({
    blocked: blocked ? [MAC] : [],
    devices: [],
    groups: [{ macs: [MAC], state }],
  }) as unknown as ParentalStatus;
const id = (c: Client, p?: ParentalStatus, w?: 'weak' | 'good') => diagnose(c, p, w, NOW).id;

describe('diagnose', () => {
  it('says the first thing that explains it', () => {
    expect(id(client())).toBe('ok');
    expect(id(client({ blocked: true, online: false }))).toBe('blocked');
    expect(id(client({ online: false }))).toBe('offline');
    expect(id(client({ waiting: true }))).toBe('waiting');
    expect(id(client({ ipv4: undefined }))).toBe('no-address');
    expect(id(client({ ipv4: '169.254.3.4' }))).toBe('own-address');
    expect(id(client(), undefined, 'weak')).toBe('weak');
    expect(id(client({ connection: { type: 'wired' } as Client['connection'] }), undefined, 'weak')).toBe(
      'ok',
    );
    expect(id(client({ limits: { down: 500, up: 0 } as Client['limits'] }))).toBe('limited');
  });

  it('knows pauses: now, until when, and soon', () => {
    expect(id(client(), parental(true, {}))).toBe('paused');
    expect(diagnose(client(), parental(true, { until: NOW + 600 }), undefined, NOW)).toEqual({
      id: 'paused-until',
      at: NOW + 600,
    });
    expect(id(client(), parental(false, { next_pause: NOW + 600 }))).toBe('soon');
    expect(id(client(), parental(false, { next_pause: NOW + 7200 }))).toBe('ok');
  });
});
