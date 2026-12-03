import { describe, expect, it } from 'vitest';
import { href, navigate, parse, route, startRouter } from './router.svelte';
import { luciUrl } from './luci';

describe('parse', () => {
  it('splits the hash into decoded segments and a query', () => {
    const r = parse('#/clients/aa%3Abb?tab=usage');
    expect(r.segments).toEqual(['clients', 'aa:bb']);
    expect(r.path).toBe('/clients/aa%3Abb');
    expect(r.query.get('tab')).toBe('usage');
  });

  it('normalises empty, missing and doubled slashes', () => {
    expect(parse('').path).toBe('/');
    expect(parse('#').segments).toEqual([]);
    expect(parse('#//wifi/').segments).toEqual(['wifi']);
    expect(parse('#wifi').path).toBe('/wifi');
  });

  it('keeps malformed escapes as they are', () => {
    expect(parse('#/x/%E0%A4%A').segments).toEqual(['x', '%E0%A4%A']);
  });
});

describe('navigation', () => {
  it('builds hash links', () => {
    expect(href('/wifi')).toBe('#/wifi');
    expect(href('wifi')).toBe('#/wifi');
  });

  it('follows the hash and can replace the history entry', async () => {
    const stop = startRouter();
    navigate('/firewall');
    await new Promise((r) => setTimeout(r, 0));
    expect(route.segments).toEqual(['firewall']);
    const length = history.length;
    navigate('/vpn', { replace: true });
    expect(route.path).toBe('/vpn');
    expect(history.length).toBe(length);
    stop();
  });
});

describe('luciUrl', () => {
  it('points at LuCI on the default port with the same scheme and host', () => {
    expect(luciUrl({ protocol: 'http:', hostname: '192.168.1.1' }, false)).toBe(
      'http://192.168.1.1/cgi-bin/luci/',
    );
    expect(luciUrl({ protocol: 'https:', hostname: 'orbo-home.lan' }, false)).toBe(
      'https://orbo-home.lan/cgi-bin/luci/',
    );
    expect(luciUrl({ protocol: 'http:', hostname: 'fd00::1' }, false)).toBe('http://[fd00::1]/cgi-bin/luci/');
  });

  // luci (#201)
  it('uses the ports of uhttpd.main', () => {
    const http = { protocol: 'http:', hostname: '192.168.1.1' };
    const https = { protocol: 'https:', hostname: '192.168.1.1' };
    expect(luciUrl(http, false, { http_port: 80, https_port: 443 })).toBe('http://192.168.1.1/cgi-bin/luci/');
    expect(luciUrl(http, false, { http_port: 8080, https_port: null })).toBe(
      'http://192.168.1.1:8080/cgi-bin/luci/',
    );
    expect(luciUrl(https, false, { http_port: 80, https_port: 8443 })).toBe(
      'https://192.168.1.1:8443/cgi-bin/luci/',
    );
    expect(luciUrl(https, false, { http_port: 80, https_port: null })).toBe(
      'http://192.168.1.1/cgi-bin/luci/',
    );
  });

  it('links to the LuCI docs in the demo', () => {
    expect(luciUrl({ protocol: 'https:', hostname: 'example.org' }, true)).toMatch(
      /^https:\/\/openwrt\.org\//,
    );
  });
});
