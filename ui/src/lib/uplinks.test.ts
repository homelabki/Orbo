// One "Internet" unless dual WAN (#217): states, event names and the events that are noise.
import { describe, expect, it } from 'vitest';
import type { PortInfo, RouterEvent, WanOverview, WanStatus } from '$api';
import { headline } from '../routes/internet/format';
import { eventText, ifaceName, quietEvent, uplinkOf, uplinkState } from './uplinks';

const st = (
  id: WanStatus['interface'],
  up: boolean,
  mwan3?: WanStatus['mwan3'],
  name?: string,
): WanStatus => ({
  interface: id,
  proto: 'dhcp',
  up,
  dns: [],
  ...(id === 'wwan' ? { device: 'phy0-sta0' } : { device: id, port: 'WAN' }),
  ...(mwan3 ? { mwan3 } : {}),
  ...(name ? { name } : {}),
});
const ov = (...uplinks: WanStatus[]): WanOverview => ({ uplinks, modems: [] });
const ev = (key: string, iface: string): RouterEvent => ({
  id: 'r1',
  ts: 1,
  type: key.startsWith('events.wan') ? 'wan-failover' : 'interface',
  severity: 'warning',
  key,
  params: { iface },
  iface,
});
const noCable = [{ device: 'wan', label: 'WAN', carrier: false }] as PortInfo[];

// The Wi-Fi uplink is the Internet; the wired WAN is down (still tracked, or left out of mwan3).
const wifi = ov(st('wan', false, 'offline'), st('wwan', true, 'online'));
const wifiOff = ov(st('wan', false, 'disabled'), st('wwan', true, 'online'));
// Dual WAN failover with Fiber down.
const dual: WanOverview = {
  ...ov(st('wan', false, 'offline', 'Fiber'), st('wan2', true, 'online', 'Cable')),
  policy: 'failover',
};

describe('uplink state with the overview', () => {
  it('an unused wired WAN is "Not in use" or "No cable", never an outage', () => {
    const wan = wifi.uplinks[0]!;
    expect(uplinkState(wan, undefined, wifi)).toEqual({ tone: 'neutral', key: 'internet.state.disabled' });
    expect(uplinkState(wan, noCable, wifi)).toEqual({ tone: 'neutral', key: 'internet.state.unplugged' });
    expect(uplinkState(wan)).toEqual({ tone: 'danger', key: 'internet.state.offline' });
    expect(uplinkState(wifi.uplinks[1]!, undefined, wifi).key).toBe('internet.state.online');
  });
  it('with dual WAN a member that is down is an outage', () => {
    expect(uplinkState(dual.uplinks[0]!, noCable, dual)).toEqual({
      tone: 'danger',
      key: 'internet.state.unplugged',
    });
  });
  it('the Internet page headline names the uplink in use', () => {
    const dualCfg = {
      policy: 'failover' as const,
      members: [
        { interface: 'wan' as const, weight: 1 },
        { interface: 'wwan' as const, weight: 1 },
      ],
      health: { track_ip: [], interval: 5, down: 5, up: 5 },
    };
    expect(headline(wifi, dualCfg).title).toBe('Online on Wi-Fi uplink.');
    expect(headline(wifi, null).body).toBe('One uplink. Add a backup to stay online when it fails.');
  });
});

describe('events', () => {
  it('names interfaces by use, IPv6 siblings included', () => {
    expect(uplinkOf('wan6')).toBe('wan');
    expect(uplinkOf('wan_6')).toBe('wan');
    expect(uplinkOf('lan')).toBeUndefined();
    expect(ifaceName('wan6', dual)).toBe('Fiber (IPv6)');
    expect(ifaceName('wwan')).toBe('Wi-Fi uplink');
    expect(ifaceName('guest')).toBe('guest');
    expect(eventText(ev('events.iface.down', 'wan6'), dual)).toBe('Fiber (IPv6) disconnected.');
  });
  it('outside dual WAN, an unused uplink going down is noise', () => {
    for (const o of [wifi, wifiOff]) {
      expect(quietEvent(ev('events.iface.down', 'wan'), o)).toBe(true);
      expect(quietEvent(ev('events.iface.down', 'wan6'), o)).toBe(true);
      expect(quietEvent(ev('events.wan.offline', 'wan'), o)).toBe(true);
      expect(quietEvent(ev('events.iface.down', 'wwan'), o)).toBe(false);
      expect(quietEvent(ev('events.iface.up', 'wan'), o)).toBe(false);
    }
    // Nothing carries the traffic: the wired WAN going down is news.
    expect(
      quietEvent(ev('events.iface.down', 'wan'), ov(st('wan', false, 'offline'), st('wwan', false))),
    ).toBe(false);
    expect(quietEvent(ev('events.wan.offline', 'wan'), dual)).toBe(false);
    expect(quietEvent(ev('events.iface.down', 'wan'))).toBe(false);
  });
});
