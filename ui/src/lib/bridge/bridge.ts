// bridge mode (#232): what the Internet screen and the setup wizard share about Repeater vs Bridge, and
// where Orbo is once the change is applied. Pure (no runes, no backend).
import type { BridgeChange } from '$api';

/** How the Wi-Fi uplink serves the LAN ports: routed with NAT (own network) or relayed (the box's network). */
export type UplinkMode = 'repeater' | 'bridge';

/**
 * Rollback timeout of a bridge switch, seconds. The computer has to get a new address (unplug and plug
 * its cable back) and open Orbo at the new address before it can press Keep: more than the usual 60 s.
 */
export const BRIDGE_TIMEOUT = 300;

/** The relayd limitations the UI lists (`bridge.limit.<key>`). */
export const LIMITS = ['ipv6', 'mdns', 'devices'] as const;

/** Where Orbo will be after the switch. */
export interface BridgeTarget {
  on: boolean;
  /** The address to open first. */
  url: string;
  /** Bridge on: Orbo's own address on the LAN ports, for a computer with a fixed address. */
  fallback?: string;
  /** The name to look for in the box's list of devices. */
  hostname: string;
  /** mesh (#250): satellite mode, not bridge mode: the main router hands out the address. */
  satellite?: boolean;
  /** mesh (#250): the main router's name. */
  main?: string;
  /** access point mode (#345), with `satellite`: behind any router, the guide says "your router". */
  ap?: boolean;
  /** switch mode (#401), with `ap`. */
  switch?: boolean;
}

const url = (address: string, port: number) => `http://${address}:${port}`;

/** From `wan.setBridge`'s reply. */
export function bridgeTarget(c: BridgeChange, on: boolean): BridgeTarget {
  const fallback = url(c.fallback, c.port);
  return on
    ? { on, url: c.address ? url(c.address, c.port) : fallback, fallback, hostname: c.hostname }
    : { on, url: fallback, hostname: c.hostname };
}

/** A fixed address for the computer in the fallback subnet (/24): the fallback's last byte + 1. */
export function fixedFor(fallback: string): string {
  const host = fallback.replace(/^https?:\/\//, '').replace(/:\d+.*$/, '');
  const p = host.split('.');
  if (p.length !== 4) return host;
  const last = +p[3]!;
  return [...p.slice(0, 3), String(last >= 254 ? last - 1 : last + 1)].join('.');
}
