// Guided connection check (#357): `orbo.check` in the mock, and the texts of every verdict.
import { describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import en from '../i18n/en.json';
import { checkFix } from '../routes/internet/check';
import type { CheckVerdict } from '../api/types';
import { createMockBackend } from './backend';
import { validHost } from './check';
import { manualClock } from './clock';

describe('orbo.check', () => {
  it('runs step by step and ends with a verdict', async () => {
    const clock = manualClock();
    const b = createMockBackend({ clock });
    unwrap(await b.session.login('root', 'anything'));
    expect(unwrap(await b.check.status())).toEqual({ running: false, steps: [] });
    expect(unwrap(await b.check.start())).toMatchObject({ running: true, steps: [] });
    clock.advance(1100);
    expect(unwrap(await b.check.start()).steps).toHaveLength(2);
    clock.advance(5000);
    const s = unwrap(await b.check.status());
    expect(s).toMatchObject({ running: false, verdict: 'ok' });
    expect(s.steps.map((x) => x.id)).toEqual(['link', 'address', 'gateway', 'internet', 'dns', 'web']);
  });

  it('checks the host of a tool and runs one at a time', async () => {
    const clock = manualClock();
    const b = createMockBackend({ clock });
    unwrap(await b.session.login('root', 'anything'));
    expect(await b.check.tool('ping', '-f')).toMatchObject({
      ok: false,
      error: { fields: { host: 'bad-value' } },
    });
    unwrap(await b.check.tool('ping', 'openwrt.org'));
    expect(await b.check.tool('dns', 'openwrt.org')).toMatchObject({
      ok: false,
      error: { kind: 'conflict' },
    });
    clock.advance(2000);
    expect(unwrap(await b.check.status()).tool).toMatchObject({ running: false });
    for (const h of ['a;reboot', '$(id)', '1.1.1', 'a b', '']) expect(validHost(h), h).toBe(false);
  });

  it('has a sentence for every verdict, and a link text where there is a link', () => {
    const all: CheckVerdict[] = [
      'none',
      'cable',
      'wifi',
      'pppoe',
      'address',
      'gateway',
      'internet',
      'dns-router',
      'dns',
      'portal',
      'web',
      'backup',
      'ok',
    ];
    const keys = en as Record<string, string>;
    for (const v of all) {
      expect(keys[`internet.check.${v}.title`], v).toBeTruthy();
      expect(keys[`internet.check.${v}.text`], v).toBeTruthy();
      expect(!!keys[`internet.check.${v}.fix`], v).toBe(!!checkFix(v));
    }
  });
});
