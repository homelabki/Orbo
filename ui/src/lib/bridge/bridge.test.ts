// bridge mode (#232): the shared helpers, the Internet screen's readers and the reconnect link (#237).
import { describe, expect, it } from 'vitest';
import type { BridgeChange, UciSection } from '$api';
import { dropReconnect, parseReconnect, reconnectToken, reconnectUrl, takeReconnect } from '$api/handoff';
import { bridgeFallback, isBridge, routedLan } from '../../routes/internet/ops';
import { bridgeTarget, fixedFor } from './bridge';

const TOKEN = '0123456789abcdef0123456789abcdef';
const change: Omit<BridgeChange, 'fallback'> = {
  status: { state: 'staged', changes: 20, checks: [] },
  hostname: 'Orbo-Attic',
  port: 8888,
};
const sec = (name: string, type: string, v: Record<string, string>): UciSection => ({
  '.anonymous': false,
  '.type': type,
  '.name': name,
  ...v,
});

describe('bridge target', () => {
  it('on: the address from the box first, the fallback as a backup', () => {
    expect(bridgeTarget({ ...change, fallback: '192.168.254.1', address: '192.168.1.37' }, true)).toEqual({
      on: true,
      url: 'http://192.168.1.37:8888',
      fallback: 'http://192.168.254.1:8888',
      hostname: 'Orbo-Attic',
    });
    expect(bridgeTarget({ ...change, fallback: '192.168.254.1' }, true).url).toBe(
      'http://192.168.254.1:8888',
    );
  });

  it('off: the router address again', () => {
    expect(bridgeTarget({ ...change, fallback: '192.168.8.1' }, false)).toEqual({
      on: false,
      url: 'http://192.168.8.1:8888',
      hostname: 'Orbo-Attic',
    });
  });

  it('a fixed address for the computer next to the fallback', () => {
    expect(fixedFor('http://192.168.254.1:8888')).toBe('192.168.254.2');
    expect(fixedFor('10.0.0.254')).toBe('10.0.0.253');
  });
});

describe('Internet screen readers', () => {
  it('bridge mode is network.relay with proto relay', () => {
    expect(isBridge({ network: { relay: sec('relay', 'interface', { proto: 'relay' }) } })).toBe(true);
    expect(
      isBridge({
        network: { relay: sec('relay', 'interface', { proto: 'relay', disabled: '1' }) },
      }),
    ).toBe(false);
    expect(isBridge({ network: {} })).toBe(false);
  });

  it('the fallback avoids the box network', () => {
    expect(bridgeFallback()).toEqual({ address: '192.168.254.1', mask: 24 });
    expect(bridgeFallback({ address: '192.168.1.37', mask: 24 }).address).toBe('192.168.254.1');
    expect(bridgeFallback({ address: '192.168.254.9', mask: 24 }).address).toBe('10.254.254.1');
    expect(bridgeFallback({ address: '192.168.3.9', mask: 16 }).address).toBe('10.254.254.1');
  });

  it('the router-mode LAN address saved while bridged', () => {
    expect(
      routedLan({ orbo: { bridge: sec('bridge', 'bridge', { lan_ipaddr: '192.168.8.1/24' }) } }),
    ).toEqual({ address: '192.168.8.1', mask: 24 });
    expect(routedLan({})).toBeUndefined();
  });
});

describe('reconnect link (#237)', () => {
  it('builds and parses the fragment', () => {
    const url = reconnectUrl('http://192.168.1.37:8888', TOKEN, '/internet');
    expect(url).toBe(`http://192.168.1.37:8888/#orbo-reconnect=${TOKEN}&to=/internet`);
    expect(parseReconnect(new URL(url).hash)).toEqual({ token: TOKEN, to: '/internet' });
    expect(reconnectUrl('http://192.168.1.37:8888/', null)).toBe('http://192.168.1.37:8888/#/');
    expect(reconnectUrl('http://10.0.0.1:8888', 'not-a-token')).toBe('http://10.0.0.1:8888/#/');
    expect(parseReconnect('#/internet')).toBeNull();
    expect(parseReconnect(`#orbo-reconnect=${TOKEN}&to=javascript:x`)).toBeNull();
    expect(parseReconnect(`#orbo-session=${TOKEN}`)).toBeNull();
  });

  it('takes the token out of the address, keeps it for this tab until dropped', () => {
    history.replaceState(null, '', `/#orbo-reconnect=${TOKEN}&to=/setup`);
    expect(takeReconnect(location)).toBe(TOKEN);
    expect(location.hash).toBe('#/setup');
    expect(sessionStorage.getItem('orbo.reconnect')).toBe(TOKEN);
    expect(takeReconnect(location)).toBe(TOKEN); // a reload
    expect(reconnectToken()).toBe(TOKEN);
    dropReconnect();
    expect(reconnectToken()).toBeNull();
    expect(takeReconnect(location)).toBeNull();
  });
});
