// lights (#400): `orbo.leds` in the demo, following router/lib/orbo/leds.uc (unit-tested there).
import type { LedsInput, LedsStatus } from '../api/types';
import { parisOffset } from './runtime';

export interface MockLeds {
  /** LEDs of the demo router; 0 in tests of a device without any. */
  count?: number;
  settings?: Partial<LedsInput>;
  /** End of the blink (clock ms). */
  until?: number;
}

const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;
const minutes = (v: string) => Number(v.slice(0, 2)) * 60 + Number(v.slice(3));

export function status(s: MockLeds, t: number): LedsStatus {
  const set = { mode: 'on' as const, start: '22:00', stop: '07:00', ...s.settings };
  const now = Math.floor(((t / 1000 + parisOffset(t)) % 86400) / 60);
  const [a, b] = [minutes(set.start), minutes(set.stop)];
  const night = a < b ? now >= a && now < b : now >= a || now < b;
  const due = set.mode === 'off' || (set.mode === 'schedule' && night);
  const blink = Math.max(0, Math.ceil(((s.until ?? 0) - t) / 1000));
  return {
    count: s.count ?? 9,
    ...set,
    clock: true,
    due,
    dark: due && !blink,
    lit: [],
    blink,
    system_off: false,
  };
}

/** The problems with `input`, or null once saved. */
export function set(s: MockLeds, input: LedsInput): Record<string, string> | null {
  const bad: Record<string, string> = {};
  if (!['on', 'off', 'schedule'].includes(input.mode)) bad.mode = 'bad-value';
  if (input.mode === 'schedule') {
    for (const k of ['start', 'stop'] as const) if (!HHMM.test(input[k])) bad[k] = 'bad-value';
    if (!Object.keys(bad).length && input.start === input.stop) bad.stop = 'bad-value';
  }
  if (Object.keys(bad).length) return bad;
  s.settings = input.mode === 'schedule' ? { ...input } : { ...s.settings, mode: input.mode };
  return null;
}
