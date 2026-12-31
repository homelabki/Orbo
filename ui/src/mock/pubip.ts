// public address (#426): `orbo.pubip` in the demo, following router/lib/orbo/pubip.uc (unit-tested there).
// Invented providers with documentation numbers (AS64496 to AS64511, RFC 5398).
import type { PublicAddressResult, PublicAddressStatus, UplinkId, WanStatus } from '../api/types';
import { UPLINKS } from './fixtures/router';

export interface MockPubip {
  auto?: boolean;
  /** When each uplink was last looked up (clock ms). */
  asked?: Partial<Record<UplinkId, number>>;
}

const TAKES = 1500;

const KNOWN: Record<UplinkId, Omit<PublicAddressResult, 'at'>> = {
  wan: {
    ipv4: {
      ip: UPLINKS.wan.ip,
      prefix: '84.12.0.0/16',
      asn: 64500,
      holder: 'EXAMPLE-FIBER - Example Fiber',
      name: 'host-201.fiber.example.net',
    },
    ipv6: {
      ip: UPLINKS.wan.ip6,
      prefix: '2a01:e0a::/32',
      asn: 64500,
      holder: 'EXAMPLE-FIBER - Example Fiber',
    },
    place: { country: 'FR', city: 'Lyon' },
  },
  wan2: {
    ipv4: {
      ip: UPLINKS.wan2.ip,
      prefix: '78.40.0.0/18',
      asn: 64501,
      holder: 'EXAMPLE-CABLE - Example Cable',
      name: 'cable-9.example.org',
    },
    place: { country: 'FR' },
  },
  wwan: {
    ipv4: {
      ip: '203.0.113.45',
      prefix: '203.0.113.0/24',
      asn: 64502,
      holder: 'EXAMPLE-MOBILE - Example Mobile',
    },
    place: { country: 'FR', registered: true },
  },
};

export function status(s: MockPubip, uplinks: WanStatus[], t: number): PublicAddressStatus {
  return {
    auto: !!s.auto,
    service: 'stat.ripe.net',
    lines: uplinks.map(({ interface: id, up }) => {
      const asked = s.asked?.[id];
      if (asked === undefined) return { interface: id, running: false, due: !!s.auto && up };
      if (t - asked < TAKES) return { interface: id, running: true, due: false };
      const at = Math.floor(asked / 1000);
      if (!up) return { interface: id, running: false, due: false, tried: at, error: 'offline' };
      return {
        interface: id,
        running: false,
        due: false,
        tried: at,
        changed: false,
        result: { at, ...KNOWN[id] },
      };
    }),
  };
}

export function lookup(s: MockPubip, id: UplinkId, t: number): void {
  s.asked = { ...s.asked, [id]: t };
}

export function configure(s: MockPubip, auto: boolean, uplinks: WanStatus[], t: number): void {
  s.auto = auto;
  if (auto)
    for (const u of uplinks) if (u.up && s.asked?.[u.interface] === undefined) lookup(s, u.interface, t);
}
