import { describe, expect, it } from 'vitest';
import { cacheName, offlinePage, pickLanguage, shellUrls, staleCaches, strategy } from './cache';

const scope = 'https://192.168.1.1:8889/';
const get = (path: string, mode?: string) => ({ method: 'GET', url: scope + path, mode });

describe('service worker cache rules (#256)', () => {
  it('names one cache per release and drops only older Orbo caches', () => {
    expect(cacheName('1.2.0')).toBe('orbo-shell-1.2.0');
    expect(staleCaches(['orbo-shell-1.1.1', 'orbo-shell-1.2.0', 'other-app'], cacheName('1.2.0'))).toEqual([
      'orbo-shell-1.1.1',
    ]);
    expect(staleCaches(['orbo-shell-1.2.0'], cacheName('1.2.0'))).toEqual([]);
  });

  it('never touches the API, the session or other origins', () => {
    expect(strategy({ method: 'POST', url: scope + 'ubus' }, scope)).toBe('pass');
    expect(strategy(get('ubus'), scope)).toBe('pass');
    expect(strategy(get('ubus/session'), scope)).toBe('pass');
    expect(strategy({ method: 'POST', url: scope + 'assets/lib-abc.js' }, scope)).toBe('pass');
    expect(strategy({ method: 'GET', url: 'https://192.168.1.1:8890/' }, scope)).toBe('pass');
    expect(strategy({ method: 'GET', url: 'http://192.168.1.1:8888/assets/a.js' }, scope)).toBe('pass');
    expect(strategy({ method: 'GET', url: 'not a url' }, scope)).toBe('pass');
  });

  it('loads pages from the router, hashed files and icons from the cache, nothing else', () => {
    expect(strategy(get('', 'navigate'), scope)).toBe('page');
    expect(strategy(get('index.html', 'navigate'), scope)).toBe('page');
    expect(strategy(get('assets/lib-B2R_aYnC.js'), scope)).toBe('cache');
    expect(strategy(get('assets/style-D4NpTfaA.css'), scope)).toBe('cache');
    expect(strategy(get('icons/icon-maskable-512.png'), scope)).toBe('cache');
    expect(strategy(get('manifest.json'), scope)).toBe('cache');
    expect(strategy(get('index.html'), scope)).toBe('pass');
    expect(strategy(get('sw.js'), scope)).toBe('pass');
    expect(strategy(get('assets/sub/x.js'), scope)).toBe('pass');
  });

  it('finds the shell files in index.html', () => {
    const html = `<link rel="icon" href="/favicon.svg" /><link rel="manifest" href="/manifest.json" />
      <script type="module" crossorigin src="/assets/index-D4.js"></script>
      <link rel="modulepreload" crossorigin href="/assets/lib-B2.js"><link rel="stylesheet" href="/assets/style-D4.css">
      <a href="https://example.org/x.js"></a><a href="/ubus"></a>`;
    expect(shellUrls(html, scope).sort()).toEqual(
      ['favicon.svg', 'manifest.json', 'assets/index-D4.js', 'assets/lib-B2.js', 'assets/style-D4.css']
        .map((p) => scope + p)
        .sort(),
    );
  });

  it('picks the offline language from the browser, English otherwise', () => {
    expect(pickLanguage(['fr-FR', 'en'], ['en', 'fr'])).toBe('fr');
    expect(pickLanguage(['de-DE', 'en-GB'], ['en', 'fr'])).toBe('en');
    expect(pickLanguage(['de'], ['en', 'fr'])).toBe('en');
  });

  it('the offline page stands alone and escapes its strings', () => {
    const html = offlinePage('en', { title: 'A <b>', text: 'T & U', retry: 'Retry', auto: '"15"' });
    expect(html).toContain('<title>A &#60;b&#62;</title>');
    expect(html).toContain('T &#38; U');
    expect(html).toContain('&#34;15&#34;');
    expect(html).toContain('<a href="">Retry</a>');
    expect(html).toContain('http-equiv="refresh"');
    expect(html).not.toMatch(/<script|src="|href="\//);
  });
});
