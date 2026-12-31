import { describe, expect, it } from 'vitest';
import type { WanStatus } from '$api';
import en from '../../i18n/en.json';
import { createMockBackend } from '../../mock/backend';
import { manualClock } from '../../mock/clock';
import { kindOf, place, problem, provider, serviceName } from './pubip';

const up = (address?: string): WanStatus => ({
  interface: 'wan',
  proto: 'dhcp',
  up: true,
  dns: [],
  ...(address ? { ipv4: { address, mask: 24 } } : {}),
});
const ipv4 = { ip: '203.0.113.7', asn: 64500, holder: 'EXAMPLE-NET - Example - Telecom' };

describe('public address (#426)', () => {
  it('tells how the line reaches the Internet without asking', () => {
    expect(kindOf(up('203.0.113.7'))).toBe('public');
    expect(kindOf(up('100.72.0.4'))).toBe('cgnat');
    expect(kindOf(up('192.168.1.20'))).toBe('private');
    expect(kindOf(up())).toBe('none');
    expect(kindOf(up(), { at: 1, ipv4 })).toBe('cgnat'); // DS-Lite
    // SFR in the box's place (#425): the provider's NAT, no other router. A plain uplink may be behind the box.
    expect(kindOf({ ...up('10.12.0.3'), provider: 'sfr' })).toBe('cgnat');
    expect(kindOf({ ...up('84.12.53.201'), provider: 'sfr' })).toBe('public');
    // Free: a public address, some of its ports.
    const free = { ...up('203.0.113.1'), provider: 'free' as const };
    expect(kindOf({ ...free, tunnel: { state: 'up', shared: true } })).toBe('cgnat');
    expect(kindOf({ ...free, tunnel: { state: 'up', shared: false } })).toBe('public');
    expect(kindOf(up('10.12.0.3'))).toBe('private');
    // Orange refuses the line and gives it a private address (#425): not "behind another router".
    expect(kindOf({ ...up('172.19.3.4'), provider: 'orange', refused: { code: '0201' } })).toBe('none');
    expect(kindOf(up('172.19.3.4'))).toBe('private');
  });

  it('names the provider, the place and the service', () => {
    expect(provider({ at: 1, ipv4 })).toBe('Example - Telecom · AS64500');
    const six = { ip: '2001:db8::1', asn: 64501 };
    expect(provider({ at: 1, ipv4: { ip: '203.0.113.7' }, ipv6: six })).toBe('AS64501');
    expect(provider({ at: 1, ipv4: { ip: '203.0.113.7' } })).toBeNull();
    expect(place({ country: 'DE' }, 'fr')).toBe('Allemagne');
    expect(place({ country: 'DE', city: 'Bonn' }, 'en')).toBe('Bonn, Germany');
    expect(place(undefined)).toBeNull();
    expect(serviceName('stat.ripe.net')).toBe('RIPEstat (RIPE NCC)');
    expect(serviceName('ip.example.org')).toBe('ip.example.org');
  });

  it('has a sentence for every error, known or not', () => {
    const line = { interface: 'wan' as const, running: false, due: false };
    const errors = ['offline', 'dns', 'no-tls', 'certificate', 'refused', 'unreachable', 'other-line', 'x'];
    for (const error of errors) expect(Object.values(en)).toContain(problem({ ...line, error }));
    expect(problem(line)).toBeNull();
  });
});

describe('orbo.pubip in the demo', () => {
  it('asks nothing by itself, then answers after a lookup', async () => {
    const clock = manualClock();
    const b = createMockBackend({ clock });
    await b.session.login('root', 'demo');
    const lines = async () => {
      const r = await b.pubip.status();
      if (!r.ok) throw new Error(r.error.message);
      return r.data.lines;
    };
    expect((await lines()).map((l) => [l.interface, l.running, l.result])).toEqual([
      ['wan', false, undefined],
      ['wan2', false, undefined],
    ]);
    expect((await b.pubip.lookup('wwan')).ok).toBe(false);
    await b.pubip.lookup('wan');
    expect((await lines()).map((l) => l.running)).toEqual([true, false]);
    clock.advance(5000);
    const [wan, wan2] = await lines();
    expect(wan!.result?.ipv4?.asn).toBe(64500);
    expect(wan2!.result).toBeUndefined();
    await b.pubip.configure(true);
    clock.advance(5000);
    expect((await lines()).every((l) => l.result && !l.due)).toBe(true);
  });
});
