// router mode (#290): the mode of the router and the flow that switches to another one.
import { describe, expect, it } from 'vitest';
import { initialConfigs } from '../../mock/fixtures';
import type { NetworkInterface, UciSection } from '$api';
import { modeOf, modeStep, upstreamOf } from './mode';
import type { Configs } from './ops';

const sec = (type: string, name: string, v: Record<string, string | string[]>): UciSection => ({
  '.anonymous': false,
  '.type': type,
  '.name': name,
  ...v,
});

/** The demo router with only a Wi-Fi uplink (repeater), optionally bridged. */
function repeater(bridge = false): Configs {
  const c = initialConfigs() as Configs;
  c.network!.wan!.disabled = '1';
  c.network!.wan2!.disabled = '1';
  c.network!.wwan = sec('interface', 'wwan', { proto: 'dhcp' });
  c.wireless!.wwan = sec('wifi-iface', 'wwan', {
    device: 'radio0',
    mode: 'sta',
    network: 'wwan',
    ssid: 'Box',
  });
  if (bridge) c.network!.relay = sec('interface', 'relay', { proto: 'relay', network: ['lan', 'wwan'] });
  return c;
}

describe('modeOf / modeStep', () => {
  it('a wired router', () => {
    const c = initialConfigs() as Configs;
    expect(modeOf(c)).toBe('router');
    expect(modeStep(c, 'router')).toEqual({ kind: 'none' });
    expect(modeStep(c, 'repeater')).toEqual({ kind: 'wwan', use: 'repeater' });
    expect(modeStep(c, 'bridge')).toEqual({ kind: 'wwan', use: 'bridge' });
    expect(modeStep(c, 'satellite')).toEqual({ kind: 'wizard', satellite: true });
  });

  it('a repeater and a bridge', () => {
    const r = repeater();
    expect(modeOf(r)).toBe('repeater');
    expect(modeStep(r, 'bridge')).toEqual({ kind: 'bridgeOn' });
    expect(modeStep(r, 'router')).toEqual({ kind: 'ports' });
    const b = repeater(true);
    expect(modeOf(b)).toBe('bridge');
    expect(modeStep(b, 'repeater')).toEqual({ kind: 'bridgeOff' });
    expect(modeStep(b, 'router')).toEqual({ kind: 'bridgeOff' });
  });

  it('satellites: leaving goes through the wizard; a main router cannot become one', () => {
    const s = initialConfigs() as Configs;
    s.orbo!.mesh = sec('mesh', 'mesh', { role: 'satellite' });
    expect(modeOf(s)).toBe('satellite');
    expect(modeStep(s, 'router')).toEqual({ kind: 'wizard', satellite: false });
    s.orbo!.mesh!.role = 'main';
    expect(modeOf(s)).toBe('router');
    expect(modeStep(s, 'satellite')).toEqual({ kind: 'blocked', reason: 'main' });
  });

  it('access point (#345): on and off through the wizard; a main router cannot become one', () => {
    const c = initialConfigs() as Configs;
    expect(modeStep(c, 'ap')).toEqual({ kind: 'wizard', satellite: 'ap' });
    c.orbo!.mesh = sec('mesh', 'mesh', { role: 'ap' });
    expect(modeOf(c)).toBe('ap');
    expect(modeStep(c, 'router')).toEqual({ kind: 'wizard', satellite: false });
    expect(modeStep(c, 'satellite')).toEqual({ kind: 'wizard', satellite: true });
    c.orbo!.mesh!.role = 'main';
    expect(modeStep(c, 'ap')).toEqual({ kind: 'blocked', reason: 'main' });
  });

  it('upstreamOf: the lease of the satellite interface', () => {
    const i = {
      interface: 'satellite',
      'ipv4-address': [{ address: '192.168.1.57', mask: 24 }],
      route: [{ target: '0.0.0.0', mask: 0, nexthop: '192.168.1.1' }],
    } as unknown as NetworkInterface;
    expect(upstreamOf([i])).toEqual({ address: '192.168.1.57', gateway: '192.168.1.1' });
    expect(upstreamOf(undefined)).toEqual({ address: undefined, gateway: undefined });
  });
});
