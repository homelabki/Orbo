import { describe, expect, it } from 'vitest';
import type { DnsStatus, UciSection } from '$api';
import {
  advanced,
  deviceNames,
  domainOf,
  dohArg,
  headline,
  isListUrl,
  isLocalDomain,
  listName,
  listsArg,
  localDomainOps,
  splitList,
  stats,
  when,
  type Configs,
} from './model';

const sec = (type: string, name: string, v: Record<string, string | string[]>, anon = false): UciSection =>
  ({ '.type': type, '.name': name, '.anonymous': anon, '.index': 0, ...v }) as UciSection;

const base: DnsStatus = {
  filtering: true,
  schedule: 'daily',
  update_at: '04:12',
  lists: [
    { id: 'dnsl_a', name: 'A', url: 'https://a.example/x', enabled: true, domains: 10, status: 'ok' },
    { id: 'dnsl_b', name: 'B', url: 'https://b.example/x', enabled: false, domains: 0, status: 'off' },
  ],
  allow: [],
  groups: [],
  domains: 1234,
  capped: false,
  max_domains: 300000,
  query_log: true,
  rebind_protection: true,
  upstream: { mode: 'encrypted', servers: [], doh: [], doh_available: true, doh_running: true },
  stats: { day: '2026-11-22', queries: 1000, blocked: 29, source: 'dnsmasq' },
  updating: false,
  queued: false,
  cron: true,
};

describe('dns model', () => {
  it('says where lookups go', () => {
    const doh = [
      { id: 'quad9' as const, name: 'Quad9', url: '', bootstrap: [], port: 5053 },
      { id: 'cloudflare' as const, name: 'Cloudflare', url: '', bootstrap: [], port: 5054 },
    ];
    expect(headline({ ...base, upstream: { ...base.upstream, doh } }).body).toBe(
      'Lookups go to Quad9 and Cloudflare over encrypted DNS-over-HTTPS.',
    );
    expect(
      headline({
        ...base,
        filtering: false,
        upstream: { ...base.upstream, mode: 'custom', servers: ['9.9.9.9'] },
      }),
    ).toEqual({ title: 'Ad and tracker filtering is off.', body: 'Lookups go to 9.9.9.9, unencrypted.' });
    expect(headline({ ...base, upstream: { ...base.upstream, mode: 'provider' } }).body).toMatch(
      /internet provider/,
    );
  });

  it('builds the four tiles from what the router measures', () => {
    const now = Math.floor(new Date(2026, 10, 22, 14, 0).getTime() / 1000);
    const [q, b, d, n] = stats({ ...base, next_update: now + 3600 }, now);
    expect(q!.value).toBe('1,000');
    expect(b).toMatchObject({ value: '29', sub: '2.9% of queries' });
    expect(d).toMatchObject({ value: '1,234', sub: 'From 1 list' });
    expect(n!.value).toBe('today 15:00');
    const off = stats({ ...base, schedule: 'manual', stats: { ...base.stats, blocked: null } }, now);
    expect(off[1]).toMatchObject({ value: '—', sub: 'Counted while the query log is on' });
    expect(off[3]!.value).toBe('When you ask');
  });

  it('says when, relative to today', () => {
    const now = Math.floor(new Date(2026, 10, 22, 14, 0).getTime() / 1000);
    expect(when(now - 86400, now)).toMatch(/^yesterday /);
    expect(when(now + 86400, now)).toMatch(/^tomorrow /);
    expect(when(now - 3 * 86400, now)).toBe('Thu 14:00');
  });

  it('names a list from its URL', () => {
    expect(listName('https://small.oisd.nl/domainswild', [])).toBe('small.oisd.nl');
    expect(listName('https://www.example.org/x.txt', ['example.org'])).toBe('example.org 2');
    expect(listName('https://raw.githubusercontent.com/a/b/master/SmartTV.txt', [])).toBe('SmartTV (raw)');
    expect(isListUrl('https://a.example/list.txt')).toBe(true);
    expect(isListUrl('https://a.example/x y')).toBe(false);
    expect(isListUrl('file:///etc/passwd')).toBe(false);
  });

  it('keeps every list when changing one', () => {
    expect(listsArg(base, (l) => l.filter((x) => x.id !== 'dnsl_a'))).toEqual([
      { id: 'dnsl_b', name: 'B', url: 'https://b.example/x', enabled: false },
    ]);
  });

  it('normalises domains and server lists', () => {
    expect(domainOf(' Shop.Example.COM. ')).toBe('shop.example.com');
    expect(domainOf('https://cdn.example.net/path')).toBe('cdn.example.net');
    expect(domainOf('localhost')).toBeNull();
    expect(domainOf('1.2.3.4')).toBeNull();
    expect(splitList('9.9.9.9, 1.1.1.1\n8.8.8.8')).toEqual(['9.9.9.9', '1.1.1.1', '8.8.8.8']);
    expect(
      dohArg([
        { id: 'quad9', url: '', bootstrap: [] },
        { id: 'custom', url: 'https://x.example/dns-query', bootstrap: ['1.2.3.4'] },
      ]),
    ).toEqual([
      { id: 'quad9' },
      { id: 'custom', url: 'https://x.example/dns-query', bootstrap: ['1.2.3.4'] },
    ]);
  });

  it('stages the local domain on the first dnsmasq', () => {
    const cfg: Configs = {
      dhcp: { cfg01: sec('dnsmasq', 'cfg01', { domain: 'lan', local: '/lan/' }, true) },
    };
    expect(localDomainOps(cfg, 'lan')).toEqual([]);
    expect(localDomainOps(cfg, 'home.lan')).toEqual([
      { op: 'set', config: 'dhcp', section: 'cfg01', values: { domain: 'home.lan', local: '/home.lan/' } },
    ]);
    const custom: Configs = {
      dhcp: { cfg01: sec('dnsmasq', 'cfg01', { domain: 'lan', local: '/x/' }, true) },
    };
    expect(localDomainOps(custom, 'home.lan')[0]).toMatchObject({ values: { domain: 'home.lan' } });
    expect(isLocalDomain('home.lan')).toBe(true);
    expect(isLocalDomain('lan')).toBe(true);
    expect(isLocalDomain('-bad')).toBe(false);
  });

  it('names devices from static leases first', () => {
    const cfg: Configs = { dhcp: { h: sec('host', 'h', { name: 'nas', ip: '192.168.1.10' }) } };
    const m = deviceNames(
      [
        { expires: 1, macaddr: 'a', ipaddr: '192.168.1.10', hostname: 'other' },
        { expires: 1, macaddr: 'b', ipaddr: '192.168.1.57', hostname: 'Kids-iPad' },
      ],
      cfg,
    );
    expect(m.get('192.168.1.10')).toBe('nas');
    expect(m.get('192.168.1.57')).toBe('Kids-iPad');
  });

  it('shows the DNS options of dhcp, orbo and https-dns-proxy', () => {
    const cfg: Configs = {
      dhcp: { cfg01: sec('dnsmasq', 'cfg01', { domain: 'home.lan', leasefile: '/tmp/x' }, true) },
      orbo: { dns: sec('dns', 'dns', { filtering: '1' }), wan: sec('uplink', 'wan', { name: 'Fiber' }) },
    };
    const files = advanced(cfg);
    expect(files.map((f) => f.path)).toEqual(['/etc/config/dhcp', '/etc/config/orbo']);
    expect(files[0]!.text).toBe("config dnsmasq\n\toption domain 'home.lan'");
    expect(files[1]!.text).not.toContain('Fiber');
  });
});
