// dns (#56): the mock `orbo.dns` shows the DNS board and stages its writes through safe apply, with
// the router plugin's ops and validation (router/lib/orbo/dns.uc).
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock(); // 22 Nov 2026, 14:02
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

describe('status', () => {
  it('matches the DNS board', async () => {
    const s = unwrap(await b.dns.status());
    expect(s.filtering).toBe(true);
    expect(s.lists.map((l) => [l.name, l.domains, l.status])).toEqual([
      ['OISD basic', 182431, 'ok'],
      ['Smart TV trackers', 3208, 'ok'],
    ]);
    expect(s.upstream.mode).toBe('encrypted');
    expect(s.upstream.doh.map((p) => [p.name, p.port])).toEqual([
      ['Quad9', 5053],
      ['Cloudflare', 5054],
    ]);
    expect(s.allow).toHaveLength(3);
    expect(s.query_log).toBe(true);
    expect(s.stats.queries).toBeGreaterThan(30000);
    expect(s.stats.blocked).toBeGreaterThan(0);
    expect(s.update_at).toBe('00:12');
    expect(s.next_update).toBeGreaterThan(Math.floor(clock.now() / 1000));
  });

  it('log: newest first, top blocked', async () => {
    const l = unwrap(await b.dns.log({ limit: 6 }));
    expect(l.enabled).toBe(true);
    expect(l.entries).toHaveLength(6);
    expect(l.entries[0]!.t).toBeGreaterThan(l.entries[5]!.t);
    expect(l.top_blocked[0]!.domain).toBe('ads.tracker-cdn.net');
    const bad = await b.dns.log({ limit: 999 });
    expect(bad.ok).toBe(false);
  });
});

describe('writes stage through safe apply', () => {
  it('filtering off removes the servers-file and is labelled DNS', async () => {
    const st = unwrap(await b.dns.setFiltering({ enabled: false }));
    expect(st.state).toBe('staged');
    const diff = unwrap(await b.apply.diff());
    expect(diff.every((c) => c.label === 'DNS')).toBe(true);
    expect(diff.some((c) => c.config === 'dhcp' && c.option === 'serversfile')).toBe(true);
    expect(unwrap(await b.dns.status()).filtering).toBe(false);
  });

  it('a no-op stages nothing', async () => {
    const st = unwrap(await b.dns.setFiltering({ enabled: true }));
    expect(st.state).toBe('idle');
  });

  it('custom upstream removes the DoH instances', async () => {
    unwrap(await b.dns.setUpstream({ mode: 'custom', servers: ['9.9.9.9'] }));
    const s = unwrap(await b.dns.status());
    expect(s.upstream).toMatchObject({ mode: 'custom', servers: ['9.9.9.9'], doh: [] });
  });

  it('adds a list and a group; validation errors carry fields', async () => {
    const cur = unwrap(await b.dns.status()).lists;
    unwrap(
      await b.dns.setLists([
        ...cur,
        { name: 'Kids extra', url: 'https://example.org/kids.txt', enabled: false },
      ]),
    );
    const lists = unwrap(await b.dns.status()).lists;
    expect(lists[2]).toMatchObject({ id: 'dnsl_kids_extra', status: 'off' });
    unwrap(await b.dns.setGroup('kids', ['dnsl_kids_extra']));
    expect(unwrap(await b.dns.status()).groups).toEqual([
      { tag: 'kids', lists: ['dnsl_kids_extra'], domains: expect.any(Number) },
    ]);
    const bad = await b.dns.setLists([{ name: '', url: "https://x/'" }]);
    expect(bad.ok).toBe(false);
    if (!bad.ok) expect(bad.error.fields).toEqual({ 'lists.0.name': 'required', 'lists.0.url': 'bad-value' });
    const badUp = await b.dns.setUpstream({ mode: 'custom', servers: ['300.1.1.1'] });
    expect(!badUp.ok && badUp.error.fields).toEqual({ 'servers.0': 'bad-value' });
  });

  it('update queues', async () => {
    expect(unwrap(await b.dns.update())).toEqual({ queued: true });
  });
});
