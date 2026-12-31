import { beforeEach, describe, expect, it } from 'vitest';
import type { SpeedSchedule, SpeedScheduleLast, SpeedScheduleLine } from '$api';
import { t } from '$i18n';
import { unwrap } from '../../api/errors';
import { createMockBackend, type MockBackend } from '../../mock/backend';
import { formOf, inputOf, lastText, parseMbps, whenText } from './speedsched';

let b: MockBackend;
let s: SpeedSchedule;

beforeEach(async () => {
  b = createMockBackend();
  unwrap(await b.session.login('root', 'x'));
  s = unwrap(await b.speedtest.schedule());
});

describe('scheduled speed test (#397)', () => {
  it('is off, and its first form ticks only lines without a data allowance', () => {
    expect(s.enabled).toBe(false);
    expect(whenText(s)).toBe(t('internet.speedsched.off'));
    // The demo's cable line (wan2) has a data allowance.
    expect(formOf(s).lines.map((l) => [l.iface, l.enabled])).toEqual([
      ['wan', true],
      ['wan2', false],
    ]);
  });

  it('reads speeds', () => {
    expect(['500', '0,8', '', ' 1000 ', 'fast', '0.01', '-5'].map(parseMbps)).toEqual([
      500_000,
      800,
      0,
      1_000_000,
      null,
      null,
      null,
    ]);
  });

  it('says which fields are wrong', () => {
    const f = formOf(s);
    f.time = '';
    f.lines[0]!.down = 'x';
    expect(inputOf(f)).toEqual({ errors: { time: true, 'wan.down': true } });
    const none = formOf(s);
    none.lines.forEach((l) => (l.enabled = false));
    expect(inputOf(none)).toEqual({ errors: { lines: true } });
    none.enabled = false;
    expect('input' in inputOf(none)).toBe(true);
  });

  it('saves and reads back', async () => {
    const f = formOf(s);
    f.frequency = 'weekly';
    f.day = 'tue';
    f.lines[0]!.down = '1000';
    const r = inputOf(f);
    if (!('input' in r)) throw new Error('input');
    const saved = unwrap(await b.speedtest.setSchedule(r.input));
    expect(saved.lines[0]).toMatchObject({ enabled: true, down_kbit: 1_000_000, up_kbit: 0, metered: false });
    expect(whenText(saved)).toBe('Every week, Tuesday at 04:00');
    const bad = await b.speedtest.setSchedule({ ...r.input, lines: [], time: '99:00' });
    expect(!bad.ok && bad.error.fields).toEqual({ time: 'bad-value' });
  });

  it('has a sentence for every verdict and reason of the router', () => {
    const on: SpeedSchedule = { ...s, enabled: true };
    const say = (last: Omit<SpeedScheduleLast, 'ts'>, more: Partial<SpeedScheduleLine> = {}) =>
      lastText(on, { ...s.lines[0]!, enabled: true, last: { ts: 1, ...last }, ...more });
    for (const reason of ['sqm', 'link', 'cpu', 'test-limit', 'wifi', 'in-use'])
      expect(say({ verdict: 'unsure', reason })!.text).not.toContain('speedsched');
    const skips = ['allowance', 'allowance-left', 'down', 'mwan3', 'running', 'in-use', 'clock', 'cancelled'];
    for (const reason of skips) expect(say({ verdict: 'skipped', reason })!.text).not.toContain('speedsched');
    expect(say({ verdict: 'ok' })!.tone).toBe('success');
    expect(say({ verdict: 'low' }, { low: 2 })!.text).toContain('2 in a row, alert at 3');
    expect(say({ verdict: 'skipped', reason: 'in-use' }, { alerted: 5 })!.tone).toBe('warning');
    expect(lastText(s, { ...s.lines[0]!, enabled: true, last: { ts: 1, verdict: 'ok' } })).toBeNull();
  });
});
