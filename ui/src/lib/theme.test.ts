import { afterEach, describe, expect, it } from 'vitest';
import { applyTheme, getThemePreference, setThemePreference } from './theme';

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
});
