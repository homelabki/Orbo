import { describe, expect, it } from 'vitest';
import { openedByName, safeUrl } from './portal';

describe('captive portal (#185)', () => {
  it('only lets http(s) addresses become links', () => {
    expect(safeUrl('http://login.hotel.example/?id=1')).toBe('http://login.hotel.example/?id=1');
    expect(safeUrl('https://login.hotel.example')).toBe('https://login.hotel.example/');
    for (const bad of ['javascript:alert(1)', 'data:text/html,x', '/login', '', undefined])
      expect(safeUrl(bad)).toBeNull();
  });

  it('knows when Orbo was opened by name', () => {
    expect(openedByName('openwrt.lan')).toBe(true);
    expect(openedByName('192.168.1.1')).toBe(false);
    expect(openedByName('[fd00::1]')).toBe(false);
  });
});
