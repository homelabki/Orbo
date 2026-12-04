import { afterEach, describe, expect, it } from 'vitest';
import { applyTheme, BAR_COLORS, getThemePreference, setThemePreference } from './theme';

describe('theme', () => {
  afterEach(() => setThemePreference('system'));

  it('follows the OS by default', () => {
    expect(getThemePreference()).toBe('system');
    applyTheme();
    expect(document.documentElement.dataset.theme).toBeUndefined();
  });

  it('forces and remembers light or dark', () => {
    setThemePreference('dark');
    expect(document.documentElement.dataset.theme).toBe('dark');
    expect(getThemePreference()).toBe('dark');
    setThemePreference('light');
    expect(document.documentElement.dataset.theme).toBe('light');
    setThemePreference('system');
    expect(document.documentElement.dataset.theme).toBeUndefined();
    expect(getThemePreference()).toBe('system');
  });

  it('sets the phone bar colour of a forced theme, back to each scheme on system (#256)', () => {
    const metas = (['light', 'dark'] as const).map((scheme) => {
      const m = document.createElement('meta');
      m.name = 'theme-color';
      m.media = `(prefers-color-scheme: ${scheme})`;
      m.content = BAR_COLORS[scheme];
      document.head.append(m);
      return m;
    });
    setThemePreference('dark');
    expect(metas.map((m) => m.content)).toEqual([BAR_COLORS.dark, BAR_COLORS.dark]);
    setThemePreference('system');
    expect(metas.map((m) => m.content)).toEqual([BAR_COLORS.light, BAR_COLORS.dark]);
    metas.forEach((m) => m.remove());
  });
});
