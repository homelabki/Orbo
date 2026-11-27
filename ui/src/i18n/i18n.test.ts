import { afterEach, describe, expect, it } from 'vitest';
import en from './en.json';
import fr from './fr.json';
import {
  fromValues,
  getLanguagePreference,
  initLanguage,
  lang,
  languages,
  setLanguage,
  setLanguagePreference,
  t,
} from './index';
import { ordinal } from '../routes/clients/detail';

const placeholders = (s: string) => (s.match(/\{\w+\}/g) ?? []).sort().join(',');

describe('t', () => {
  afterEach(() => setLanguage('en'));

  it('returns the English string', () => {
    expect(t('app.name')).toBe('Orbo');
  });
  it('falls back to the key and fills placeholders', () => {
    expect(t('missing.{n}', { n: 3 })).toBe('missing.3');
  });
  it('switches to French and back, and sets <html lang>', async () => {
    await setLanguage('fr');
    expect(lang()).toBe('fr');
    expect(document.documentElement.lang).toBe('fr');
    expect(t('login.submit')).toBe((fr as Record<string, string>)['login.submit']);
    await setLanguage('en');
    expect(t('login.submit')).toBe('Sign in');
  });
});

describe('dictionaries (#80)', () => {
  it('lists French', () => {
    expect(languages).toEqual(['en', 'fr']);
  });
  it('fr.json has every English key, no other key, and the same placeholders', () => {
    const e = en as Record<string, string>;
    const f = fr as Record<string, string>;
    expect(Object.keys(f).filter((k) => !(k in e))).toEqual([]);
    expect(Object.keys(e).filter((k) => !(k in f))).toEqual([]);
    expect(Object.keys(e).filter((k) => placeholders(e[k]!) !== placeholders(f[k]!))).toEqual([]);
    expect(Object.keys(f).filter((k) => !f[k]!.trim())).toEqual([]);
  });
});

describe('French ordinals (#173)', () => {
  afterEach(() => setLanguage('en'));

  it('says 1er but 21e, and 1st, 21st in English', async () => {
    expect([1, 2, 21, 11].map(ordinal)).toEqual(['1st', '2nd', '21st', '11th']);
    await setLanguage('fr');
    expect([1, 2, 21, 11].map(ordinal)).toEqual(['1er', '2e', '21e', '11e']);
  });
});

describe('fromValues (#175)', () => {
  it('reads the build form (values in en.json key order) and the JSON form', () => {
    const keys = Object.keys(en);
    const values: (string | null)[] = keys.map(() => null);
    values[keys.indexOf('login.submit')] = 'Se connecter';
    expect(fromValues(values)).toEqual({ 'login.submit': 'Se connecter' });
    expect(fromValues({ 'app.name': 'Orbo' })).toEqual({ 'app.name': 'Orbo' });
  });
});

describe('language preference', () => {
  afterEach(() => {
    localStorage.clear();
    return setLanguage('en');
  });

  it('defaults to English and remembers French', async () => {
    expect(getLanguagePreference()).toBe('en');
    setLanguagePreference('fr');
    expect(getLanguagePreference()).toBe('fr');
    await initLanguage();
    expect(lang()).toBe('fr');
    setLanguagePreference('en');
    expect(localStorage.getItem('orbo.lang')).toBeNull();
  });
  it('ignores an unknown saved language', () => {
    localStorage.setItem('orbo.lang', 'xx');
    expect(getLanguagePreference()).toBe('en');
  });
});
