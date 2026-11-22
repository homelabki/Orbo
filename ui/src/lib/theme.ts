// Theme: follows the OS by default; Settings › Appearance can force Light or Dark.
// A forced theme sets <html data-theme="light|dark">; tokens.css does the rest (no component branches on it).
export type ThemePreference = 'system' | 'light' | 'dark';

const KEY = 'orbo.theme';

export function getThemePreference(): ThemePreference {
  try {
    const v = localStorage.getItem(KEY);
    return v === 'light' || v === 'dark' ? v : 'system';
  } catch {
    return 'system';
  }
}

/** Apply a preference to <html>. Called once before mounting so there is no flash of the wrong theme. */
export function applyTheme(
  pref: ThemePreference = getThemePreference(),
  root = document.documentElement,
): void {
  if (pref === 'system') delete root.dataset.theme;
  else root.dataset.theme = pref;
}

export function setThemePreference(pref: ThemePreference): void {
  try {
    if (pref === 'system') localStorage.removeItem(KEY);
    else localStorage.setItem(KEY, pref);
  } catch {
    /* storage unavailable: the choice lasts for this page only */
  }
  applyTheme(pref);
}
