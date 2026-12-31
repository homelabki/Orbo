import { expect, it } from 'vitest';
import { poeText } from './poe';

it('says what the port does, and what is waiting', () => {
  expect(poeText({ enabled: true, state: 'on', watts: 9.4 })).toBe('On · 9.4 W');
  expect(poeText({ enabled: false, state: 'on', watts: 9.4 })).toBe('On, off once applied');
  expect(poeText({ enabled: false, state: 'off' })).toBe('Off');
  expect(poeText({ enabled: true, state: 'off', restarting: true })).toBe('Restarting the device…');
  expect(poeText({ enabled: true, state: 'unknown' })).toBe('Unknown');
});
