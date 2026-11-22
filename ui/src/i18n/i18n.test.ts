import { describe, expect, it } from 'vitest';
import { t } from './index';

describe('t', () => {
  it('returns the English string', () => {
    expect(t('app.name')).toBe('Orbo');
  });
  it('falls back to the key and fills placeholders', () => {
    expect(t('missing.{n}', { n: 3 })).toBe('missing.3');
  });
});
