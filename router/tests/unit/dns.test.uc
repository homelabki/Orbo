// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// dns (#56): pure logic of router/lib/orbo/dns.uc — list parsing and compilation, the allowlist,
// upstream / filtering / lists / group ops, schedule, day counters and the query log.

'use strict';

import { test, eq, ok, done } from 't';
import * as D from 'orbo.dns';
import * as U from 'orbo.uciops';

const DNSMASQ = 'cfg01411c';

function cfg() {
	return {
		dhcp: {
			[DNSMASQ]: { '.type': 'dnsmasq', '.name': DNSMASQ, '.index': 0, domain: 'lan', local: '/lan/', rebind_protection: '1' },
			lan: { '.type': 'dhcp', '.name': 'lan', '.index': 1, interface: 'lan' },
		},
		orbo: {
			main: { '.type': 'orbo', '.name': 'main', '.index': 0 },
			dns: { '.type': 'dns', '.name': 'dns', '.index': 1, filtering: '1', allow: ['shop.example.com'] },
			dnsl_oisd: { '.type': 'dns_list', '.name': 'dnsl_oisd', '.index': 2, name: 'OISD basic', url: 'https://big.oisd.nl/domainswild', enabled: '1' },
			dnsl_tv: { '.type': 'dns_list', '.name': 'dnsl_tv', '.index': 3, name: 'Smart TV', url: 'https://example.org/tv.txt', enabled: '0' },
		},
		'https-dns-proxy': {
			config: { '.type': 'main', '.name': 'config', '.index': 0, dnsmasq_config_update: '*', force_dns: '1' },
			cfg01: { '.type': 'https-dns-proxy', '.name': 'cfg01', '.index': 1, resolver_url: 'https://cloudflare-dns.com/dns-query', bootstrap_dns: '1.1.1.1,1.0.0.1', listen_port: '5053' },
		},
	};
}

test('parse_line: hosts, plain, adblock, dnsmasq, comments', () => {
	eq(D.parse_line('0.0.0.0 ads.example.com tracker.example.org # inline'), ['ads.example.com', 'tracker.example.org']);
	eq(D.parse_line('127.0.0.1\tAds.Example.COM.'), ['ads.example.com']);
	eq(D.parse_line('ads.example.com'), ['ads.example.com']);
	eq(D.parse_line('*.wild.example.com'), ['wild.example.com']);
	eq(D.parse_line('||ads.example.com^'), ['ads.example.com']);
	eq(D.parse_line('||ads.example.com^$third-party'), []);
	eq(D.parse_line('||ads.example.com/path'), []);
	eq(D.parse_line('address=/ads.example.com/0.0.0.0'), ['ads.example.com']);
	eq(D.parse_line('local=/ads.example.com/'), ['ads.example.com']);
	eq(D.parse_line('server=/ads.example.com/'), ['ads.example.com']);
	for (let l in ['# comment', '! adblock comment', '[Adblock Plus 2.0]', '', '   ', '127.0.0.1 localhost', '::1 ip6-localhost',
		'0.0.0.0 0.0.0.0', '1.2.3.4', '192.168.1.1 router.lan', 'nodot', 'bad_-.example.com-', 'a..b'])
		eq(D.parse_line(l), [], l);
	eq(D.parse_line(null), []);
});

test('domain_of and is_url', () => {
	eq(D.domain_of('Sub.Example.com.'), 'sub.example.com');
	eq(D.domain_of('_dmarc.example.com'), '_dmarc.example.com');
	eq(D.domain_of('-bad.example.com'), null);
	eq(D.domain_of(sprintf('%s.com', join('', map([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64], () => 'a')))), null, 'label > 63');
	ok(D.is_url('https://big.oisd.nl/domainswild'));
	ok(D.is_url('http://127.0.0.1:18080/list.txt?x=1&y=2'));
	ok(!D.is_url('ftp://example.com/x'));
	ok(!D.is_url("https://example.com/x'; rm -rf /"));
	ok(!D.is_url('https://example.com/a b'));
	ok(!D.is_url('https://example.com/`id`'));
	eq(D.shell_quote("a'b"), "'a'\\''b'");
});

test('collector: dedup and cap; servers_each: blocks, allowlist wins over a blocked parent', () => {
	const c = D.collector(3);

	for (let d in ['a.example', 'b.example', 'a.example', 'shop.example.com', 'x.shop.example.com'])
		D.collect(c, d);

	eq(c.n, 3);
	ok(c.capped);

	const c2 = D.collector(100);

	for (let d in ['ads.example', 'example.com', 'x.shop.example.com', 'shop.example.com', 'tracker.example'])
		D.collect(c2, d);

	const out = [];
	const n = D.servers_each(c2, ['shop.example.com', 'not a domain'], (l) => push(out, l));

	eq(n, 3);
	eq(sort(out), sort([
		'server=/ads.example/\n', 'server=/example.com/\n', 'server=/tracker.example/\n',
		'server=/shop.example.com/#\n',
	]));
});

test('settings: defaults and bounds', () => {
	eq(D.settings(null), { filtering: false, schedule: 'daily', update_at: '04:12', max_domains: 300000, max_list_bytes: 20971520, allow: [] });
	eq(D.settings({ filtering: '1', schedule: 'weekly', update_at: '00:12', max_domains: '5', max_list_bytes: '2048', allow: ['ok.example', 'bad'] }),
		{ filtering: true, schedule: 'weekly', update_at: '00:12', max_domains: 300000, max_list_bytes: 2048, allow: ['ok.example'] });
	eq(D.settings({ schedule: 'hourly', update_at: '25:00' }).schedule, 'daily');
});

test('lists_of, groups_of, confdir, servers path', () => {
	const c = cfg();

	c.orbo.dnsg_kids = { '.type': 'dns_group', '.name': 'dnsg_kids', '.index': 4, tag: 'kids', list: ['dnsl_tv', 'gone'] };

	eq(D.lists_of(c.orbo), [
		{ id: 'dnsl_oisd', name: 'OISD basic', url: 'https://big.oisd.nl/domainswild', enabled: true },
		{ id: 'dnsl_tv', name: 'Smart TV', url: 'https://example.org/tv.txt', enabled: false },
	]);
	eq(D.groups_of(c.orbo), [{ tag: 'kids', lists: ['dnsl_tv'] }]);
	eq(D.confdir_of(c.dhcp[DNSMASQ]), '/tmp/dnsmasq.cfg01411c.d');
	eq(D.confdir_of({ '.name': 'x', confdir: '/tmp/dnsmasq.d,*.conf' }), '/tmp/dnsmasq.d');
	eq(D.servers_path(c.dhcp[DNSMASQ]), '/tmp/dnsmasq.cfg01411c.d/.orbo-blocklist.servers');
	eq(D.group_path('kids'), '/tmp/orbo/dns/groups/kids.servers');
});

test('upstream_of: provider, encrypted, custom; conditional forwarding ignored', () => {
	const c = cfg(), sec = c.dhcp[DNSMASQ];

	eq(D.upstream_of(sec, c['https-dns-proxy']).mode, 'provider');
	sec.noresolv = '1';
	sec.server = ['127.0.0.1#5053', '/corp.example/10.0.0.1'];
	eq(D.upstream_of(sec, c['https-dns-proxy']), {
		mode: 'encrypted', servers: [],
		doh: [{ id: 'cloudflare', name: 'Cloudflare', url: 'https://cloudflare-dns.com/dns-query', bootstrap: ['1.1.1.1', '1.0.0.1'], port: 5053 }],
	});
	sec.server = ['9.9.9.9', '127.0.0.1#5054'];
	eq(D.upstream_of(sec, {}), { mode: 'custom', servers: ['9.9.9.9', '127.0.0.1#5054'], doh: [] });
});

test('upstream_ops: encrypted → Orbo instances, the package defaults go, dnsmasq points at them', () => {
	const c = cfg();

	c.dhcp[DNSMASQ].server = ['/corp.example/10.0.0.1'];

	const r = D.upstream_ops(c, { mode: 'encrypted', doh: [{ id: 'quad9' }, { id: 'custom', url: 'https://doh.example.net/dns-query', bootstrap: ['192.0.2.1'] }] });

	eq(r[1], null);
	eq(r[0], [
		{ op: 'set', config: 'dhcp', section: DNSMASQ, values: { noresolv: '1', server: ['/corp.example/10.0.0.1', '127.0.0.1#5053', '127.0.0.1#5054'] } },
		{ op: 'set', config: 'https-dns-proxy', section: 'config', values: { dnsmasq_config_update: '-', force_dns: '0', heartbeat_domain: '-' } },
		{ op: 'delete', config: 'https-dns-proxy', section: 'cfg01' },
		{ op: 'add', config: 'https-dns-proxy', type: 'https-dns-proxy', name: 'orbo_doh1', values: { resolver_url: 'https://dns.quad9.net/dns-query', bootstrap_dns: '9.9.9.9,149.112.112.112', listen_addr: '127.0.0.1', listen_port: '5053' } },
		{ op: 'add', config: 'https-dns-proxy', type: 'https-dns-proxy', name: 'orbo_doh2', values: { resolver_url: 'https://doh.example.net/dns-query', bootstrap_dns: '192.0.2.1', listen_addr: '127.0.0.1', listen_port: '5054' } },
	]);

	// Default pair when no provider is given (also for an empty list, which rpcd fills in).
	const d = D.upstream_ops(c, { mode: 'encrypted', doh: [] })[0];

	eq(d[3].values.resolver_url, 'https://dns.quad9.net/dns-query');
	eq(d[4].values.resolver_url, 'https://cloudflare-dns.com/dns-query');
});

test('upstream_ops: provider and custom remove every instance (the proxy then makes no request)', () => {
	const c = cfg();
	const r = D.upstream_ops(c, { mode: 'custom', servers: ['9.9.9.9', '1.1.1.1#53'] });

	eq(r[0], [
		{ op: 'set', config: 'dhcp', section: DNSMASQ, values: { noresolv: '1', server: ['9.9.9.9', '1.1.1.1#53'] } },
		{ op: 'set', config: 'https-dns-proxy', section: 'config', values: { dnsmasq_config_update: '-', force_dns: '0', heartbeat_domain: '-' } },
		{ op: 'delete', config: 'https-dns-proxy', section: 'cfg01' },
	]);
	eq(filter(D.upstream_ops(c, { mode: 'provider' })[0], (o) => o.config == 'dhcp'), [], 'noresolv and server already unset');
});

test('upstream_ops: validation', () => {
	const c = cfg();

	eq(D.upstream_ops(c, { mode: 'x' })[1], { mode: 'bad-value' });
	eq(D.upstream_ops(c, { mode: 'custom' })[1], { servers: 'required' });
	eq(D.upstream_ops(c, { mode: 'custom', servers: ['1.2.3.4', '300.1.1.1', '127.0.0.1#5053', '1.1.1.1#99999', 'x'] })[1],
		{ servers: 'too-many' });
	eq(D.upstream_ops(c, { mode: 'custom', servers: ['300.1.1.1', '127.0.0.1#5053', '1.1.1.1#99999'] })[1],
		{ 'servers.0': 'bad-value', 'servers.1': 'bad-value', 'servers.2': 'bad-value' });
	eq(D.upstream_ops(c, { mode: 'encrypted', doh: [{ id: 'quad9' }, { id: 'google' }, { id: 'cloudflare' }] })[1], { doh: 'too-many' });
	eq(D.upstream_ops(c, { mode: 'encrypted', doh: [{ id: 'nope' }, { id: 'custom', url: 'http://plain.example/dns-query' }] })[1],
		{ 'doh.0.id': 'bad-value', 'doh.1.url': 'bad-value', 'doh.1.bootstrap': 'required' });
	eq(D.upstream_ops({ dhcp: {} }, { mode: 'provider' })[1], { dhcp: 'not-found' });
});

test('wizard_doh: adds the default pair only when the ports have no instance', () => {
	const c = cfg();
	let b = U.builder(c);

	D.wizard_doh(b);
	eq(map(b.ops(), (o) => [o.op, o.section ?? o.name]), [['set', 'config'], ['delete', 'cfg01'], ['add', 'orbo_doh1'], ['add', 'orbo_doh2']]);

	c['https-dns-proxy'].cfg02 = { '.type': 'https-dns-proxy', '.name': 'cfg02', '.index': 2, resolver_url: 'https://dns.google/dns-query', listen_port: '5054' };
	b = U.builder(c);
	D.wizard_doh(b);
	eq(b.ops(), []);
});

test('filtering_ops: on/off, allowlist, query log, rebind, schedule', () => {
	const c = cfg();

	delete c.orbo.dns;

	let r = D.filtering_ops(c, { enabled: true, allow: ['Shop.Example.com', 'shop.example.com'], query_log: true, schedule: 'weekly', update_at: '00:12' });

	eq(r[1], null);
	eq(r[0], [
		{ op: 'add', config: 'orbo', type: 'dns', name: 'dns', values: { filtering: '1', schedule: 'weekly', update_at: '00:12', allow: ['shop.example.com'] } },
		{ op: 'set', config: 'dhcp', section: DNSMASQ, values: { serversfile: '/tmp/dnsmasq.cfg01411c.d/.orbo-blocklist.servers', logqueries: '1', logfacility: '/tmp/orbo-dns-query.log' } },
	]);

	const c2 = cfg();

	c2.dhcp[DNSMASQ].serversfile = '/tmp/dnsmasq.cfg01411c.d/.orbo-blocklist.servers';
	c2.dhcp[DNSMASQ].logqueries = '1';
	c2.dhcp[DNSMASQ].logfacility = '/tmp/orbo-dns-query.log';
	r = D.filtering_ops(c2, { enabled: false, query_log: false, rebind_protection: false });
	eq(r[0], [
		{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '0' } },
		{ op: 'set', config: 'dhcp', section: DNSMASQ, values: { serversfile: '', logqueries: '', logfacility: '', rebind_protection: '0' } },
	]);

	// A servers-file of the user's own is left alone when filtering goes off.
	c2.dhcp[DNSMASQ].serversfile = '/etc/my.servers';
	eq(D.filtering_ops(c2, { enabled: false })[0], [{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '0' } }]);

	eq(D.filtering_ops(cfg(), {})[0], [], 'nothing asked, nothing staged');
	eq(D.filtering_ops(cfg(), { enabled: 'yes', schedule: 'hourly', update_at: '7', allow: ['ok.example', 'nope'] })[1],
		{ enabled: 'bad-value', schedule: 'bad-value', update_at: 'bad-value', 'allow.1': 'bad-value' });
	eq(D.filtering_ops(cfg(), null)[1], { enabled: 'required' });
});

test('lists_ops: add, keep, delete, order, validation', () => {
	const c = cfg();

	c.orbo.dnsg_kids = { '.type': 'dns_group', '.name': 'dnsg_kids', '.index': 4, tag: 'kids', list: ['dnsl_tv', 'dnsl_oisd'] };

	let r = D.lists_ops(c, [
		{ id: 'dnsl_oisd', name: 'OISD basic', url: 'https://big.oisd.nl/domainswild', enabled: false },
		{ name: 'Smart TV!', url: 'https://example.org/tv2.txt' },
	]);

	eq(r[1], null);
	eq(r[2], ['dnsl_oisd', 'dnsl_smart_tv']);
	eq(r[0], [
		{ op: 'set', config: 'orbo', section: 'dnsl_oisd', values: { enabled: '0' } },
		{ op: 'add', config: 'orbo', type: 'dns_list', name: 'dnsl_smart_tv', values: { name: 'Smart TV!', url: 'https://example.org/tv2.txt', enabled: '1' } },
		{ op: 'delete', config: 'orbo', section: 'dnsl_tv' },
		{ op: 'set', config: 'orbo', section: 'dnsg_kids', values: { list: ['dnsl_oisd'] } },
	]);

	// Reordering needs an order op over the whole config.
	r = D.lists_ops(cfg(), [
		{ id: 'dnsl_tv', name: 'Smart TV', url: 'https://example.org/tv.txt', enabled: false },
		{ id: 'dnsl_oisd', name: 'OISD basic', url: 'https://big.oisd.nl/domainswild', enabled: true },
	]);
	eq(r[0], [{ op: 'order', config: 'orbo', sections: ['main', 'dns', 'dnsl_tv', 'dnsl_oisd'] }]);

	eq(D.lists_ops(cfg(), [{ name: '', url: 'ftp://x' }, { name: 'a', url: 'https://a.example/l' }, { name: 'b', url: 'https://a.example/l', enabled: 1, id: 'x-y' }])[1], {
		'lists.0.name': 'required', 'lists.0.url': 'bad-value', 'lists.2.url': 'exists', 'lists.2.enabled': 'bad-value', 'lists.2.id': 'bad-value',
	});
	eq(D.lists_ops(cfg(), null)[1], { lists: 'required' });
});

test('group_ops: add, replace, remove, validation', () => {
	const c = cfg();

	eq(D.group_ops(c, 'kids', ['dnsl_tv', 'dnsl_tv'])[0], [
		{ op: 'add', config: 'orbo', type: 'dns_group', name: 'dnsg_kids', values: { tag: 'kids', list: ['dnsl_tv'] } },
	]);
	c.orbo.dnsg_kids = { '.type': 'dns_group', '.name': 'dnsg_kids', '.index': 4, tag: 'kids', list: ['dnsl_tv'] };
	eq(D.group_ops(c, 'kids', [])[0], [{ op: 'delete', config: 'orbo', section: 'dnsg_kids' }]);
	eq(D.group_ops(c, 'kids', ['dnsl_tv'])[0], []);
	eq(D.group_ops(c, 'bad tag', ['nope'])[1], { tag: 'bad-value', 'lists.0': 'not-found' });
});

test('schedule: last and next slot, list_due', () => {
	const now = timelocal({ year: 2026, mon: 11, mday: 25, hour: 10, min: 0, sec: 0 });	// a Wednesday
	const at = (d, h, m) => timelocal({ year: 2026, mon: 11, mday: d, hour: h, min: m, sec: 0 });

	eq(D.last_slot('daily', '04:12', now), at(25, 4, 12));
	eq(D.last_slot('daily', '23:30', now), at(24, 23, 30));
	eq(D.next_slot('daily', '04:12', now), at(26, 4, 12));
	eq(D.last_slot('weekly', '04:12', now), at(23, 4, 12));
	eq(D.next_slot('weekly', '04:12', now), at(30, 4, 12));
	eq(D.last_slot('manual', '04:12', now), null);

	const l = { id: 'x', url: 'https://a.example/l' };
	const set = { schedule: 'daily', update_at: '04:12' };
	const meta = { url: l.url, status: 'ok', updated_at: at(25, 4, 13), checked_at: at(25, 4, 13) };

	ok(!D.list_due(l, meta, true, set, now, false), 'fresh');
	ok(D.list_due(l, meta, true, set, now, true), 'forced');
	ok(D.list_due(l, meta, false, set, now, false), 'file gone (reboot)');
	ok(D.list_due(l, { ...meta, url: 'https://b.example' }, true, set, now, false), 'url changed');
	ok(D.list_due(l, { ...meta, updated_at: at(24, 4, 13), checked_at: at(24, 4, 13) }, true, set, now, false), 'yesterday');
	ok(!D.list_due(l, { ...meta, updated_at: at(24, 4, 13) }, true, { ...set, schedule: 'manual' }, now, false), 'manual');
	ok(!D.list_due(l, { ...meta, status: 'error', checked_at: now - 600 }, true, set, now, false), 'failed, retried later');
	ok(D.list_due(l, { ...meta, status: 'error', checked_at: now - 3600 }, true, set, now, false), 'failed an hour ago');
	eq(D.fingerprint(['a'], { a: { updated_at: 5, domains: 2 } }, ['z', 'y'], 10), '10|y,z|a:5:2');
});

test('counters: metrics total, day counters across restarts and days', () => {
	eq(D.metrics_total(null), null);
	eq(D.metrics_total({ dns_queries_forwarded: 10, dns_local_answered: 5, dns_auth_answered: 0, dns_stale_answered: 1, dhcp_ack: 99 }), 16);

	const t0 = timelocal({ year: 2026, mon: 11, mday: 23, hour: 10, min: 0, sec: 0 });
	let st = D.stats_step(null, 100, null, t0);

	eq(st, { day: '2026-11-23', queries: 0, since: t0, last: 100 });
	st = D.stats_step(st, 150, 3, t0 + 60);
	eq([st.queries, st.blocked, st.blocked_since], [50, 3, t0 + 60]);
	st = D.stats_step(st, 20, 1, t0 + 120);	// dnsmasq restarted
	eq([st.queries, st.blocked], [70, 4]);
	eq(D.stats_view(st, 25, t0 + 150), { day: '2026-11-23', queries: 75, blocked: 4, source: 'dnsmasq', since: t0, blocked_since: t0 + 60 });
	st = D.stats_step(st, 30, null, t0 + 180);	// query log off
	eq(st.blocked, null);
	eq(D.stats_view(st, null, t0 + 180).blocked, null);
	st = D.stats_step(st, 40, null, t0 + 86400);	// next day
	eq([st.day, st.queries], ['2026-11-24', 0]);
	eq(D.stats_view(st, null, t0 + 2 * 86400), { day: '2026-11-25', queries: 0, blocked: null, source: 'none' });
});

test('query log: lines → entries, blocked count, top blocked, bounded', () => {
	const now = timelocal({ year: 2026, mon: 11, mday: 23, hour: 14, min: 3, sec: 0 });
	const L = (s) => `Nov 23 14:02:11 dnsmasq[1234]: ${s}`;
	const s = D.log_state(null);
	const n = D.log_ingest(s, [
		L('dnsmasq-dhcp line that is not a query'),
		L('17 192.168.1.23/53000 query[A] Ads.Example.com from 192.168.1.23'),
		L('17 192.168.1.23/53000 config ads.example.com is NXDOMAIN'),
		L('18 192.168.1.20/41000 query[AAAA] example.org from 192.168.1.20'),
		L('18 192.168.1.20/41000 forwarded example.org to 127.0.0.1#5053'),
		L('18 192.168.1.20/41000 reply example.org is 2001:db8::1'),
		L('19 192.168.1.20/41001 query[A] router.lan from 192.168.1.20'),
		L('19 192.168.1.20/41001 /tmp/hosts/dhcp.cfg01411c router.lan is 192.168.1.1'),
		L('20 192.168.1.24/41002 query[A] ads.example.com from 192.168.1.24'),
		L('20 192.168.1.24/41002 config ads.example.com is NXDOMAIN'),
		L('21 192.168.1.23/41003 query[A] cdn.example from 192.168.1.23'),
		L('21 192.168.1.23/41003 cached cdn.example is 192.0.2.7'),
		L('22 192.168.1.23/41004 query[A] slow.example from 192.168.1.23'),
	], now);

	eq(n, 2);
	eq(map(s.entries, (e) => [e.domain, e.type, e.client, e.result]), [
		['ads.example.com', 'A', '192.168.1.23', 'blocked'],
		['example.org', 'AAAA', '192.168.1.20', 'allowed'],
		['router.lan', 'A', '192.168.1.20', 'local'],
		['ads.example.com', 'A', '192.168.1.24', 'blocked'],
		['cdn.example', 'A', '192.168.1.23', 'cached'],
	]);
	eq(s.entries[0].t, timelocal({ year: 2026, mon: 11, mday: 23, hour: 14, min: 2, sec: 11 }));
	eq(keys(s.pending), ['22'], 'waits for its answer in the next run');

	// The answer arrives in the next run.
	D.log_ingest(s, [L('22 192.168.1.23/41004 forwarded slow.example to 127.0.0.1#5053')], now);
	eq(s.entries[5].domain, 'slow.example');

	const v = D.log_view(s, 2, true);

	eq(v.enabled, true);
	eq(map(v.entries, (e) => e.domain), ['slow.example', 'cdn.example']);
	eq(v.top_blocked, [{ domain: 'ads.example.com', count: 2, client: '192.168.1.23' }]);

	// Bounded ring.
	const many = [];

	for (let i = 0; i < 500; i++)
		push(many, L(`${1000 + i} 192.168.1.9/1 query[A] d${i}.example from 192.168.1.9`), L(`${1000 + i} 192.168.1.9/1 config d${i}.example is NXDOMAIN`));

	eq(D.log_ingest(s, many, now), 500);
	eq(length(s.entries), D.LOG_LEN);
	eq(s.entries[D.LOG_LEN - 1].domain, 'd499.example');

	// A December line read on New Year's Day is from last year.
	const jan = timelocal({ year: 2027, mon: 1, mday: 1, hour: 0, min: 0, sec: 30 });

	eq(localtime(D.parse_log_line('Dec 31 23:59:59 dnsmasq[1]: 1 10.0.0.2/5 query[A] a.example from 10.0.0.2', jan).t).year, 2026);
});

test('cron line detection', () => {
	ok(D.cron_installed('* * * * * /usr/libexec/orbo-traffic sample\n* * * * * /usr/libexec/orbo-dns tick\n'));
	ok(!D.cron_installed('# * * * * * /usr/libexec/orbo-dns tick\n'));
	ok(!D.cron_installed(null));
});

/* ── statistics (#294) ───────────────────────────────────────────────── */

test('statistics: lookups per hour and per day, top names, devices, one device', () => {
	const now = timelocal({ year: 2026, mon: 11, mday: 23, hour: 14, min: 3, sec: 0 });
	const L = (hm, s) => `Nov 23 ${hm}:11 dnsmasq[1234]: ${s}`;
	const Y = (s) => `Nov 22 20:15:02 dnsmasq[1234]: ${s}`;
	const s = D.log_state(null), ins = D.ins_state(null);

	D.log_ingest(s, [
		Y('5 192.168.1.23/50000 query[A] www.youtube.com from 192.168.1.23'),
		Y('5 192.168.1.23/50000 forwarded www.youtube.com to 127.0.0.1#5053'),
		Y('5 192.168.1.23/50000 reply www.youtube.com is <CNAME>'),
		L('13:58', '17 192.168.1.23/53000 query[A] doubleclick.net from 192.168.1.23'),
		L('13:58', '17 192.168.1.23/53000 config doubleclick.net is 0.0.0.0'),
		L('14:01', '18 192.168.1.20/41000 query[HTTPS] api.spotify.com from 192.168.1.20'),
		L('14:01', '18 192.168.1.20/41000 forwarded api.spotify.com to 127.0.0.1#5053'),
		L('14:01', '18 192.168.1.20/41000 reply api.spotify.com is NODATA'),
		L('14:02', '19 192.168.1.23/41001 query[A] www.youtube.com from 192.168.1.23'),
		L('14:02', '19 192.168.1.23/41001 cached www.youtube.com is <CNAME>'),
		L('14:02', '20 192.168.1.23/41002 query[AAAA] www.youtube.com from 192.168.1.23'),
		L('14:02', '20 192.168.1.23/41002 forwarded www.youtube.com to 127.0.0.1#5053'),
		L('14:02', '20 192.168.1.23/41002 reply youtube-ui.l.google.com is 2a00:1450:4007:80f::200e'),
		L('14:02', '21 fe80::1c2:3ff:fe44:5566/41003 query[A] doubleclick.net from fe80::1c2:3ff:fe44:5566'),
		L('14:02', '21 fe80::1c2:3ff:fe44:5566/41003 config doubleclick.net is NXDOMAIN'),
	], now, ins);

	const v = D.ins_view(D.ins_prune(ins, now), '24h', '192.168.1.23', now, true);

	eq(v.range, '24h');
	eq(length(v.buckets), 24);
	eq(v.buckets[23], { t: now - now % 3600, allowed: 3, blocked: 1 });
	eq(v.buckets[22], { t: now - now % 3600 - 3600, allowed: 0, blocked: 1 });
	eq([v.lookups, v.blocked, v.cached], [6, 2, 1], 'yesterday 20:15 is within 24 h');
	eq(v.devices, 3, 'today only');
	eq(v.top_domains, [{ domain: 'www.youtube.com', count: 2 }, { domain: 'api.spotify.com', count: 1 }]);
	eq(v.top_blocked, [{ domain: 'doubleclick.net', count: 2, client: '192.168.1.23' }]);
	eq(v.top_clients, [
		{ client: '192.168.1.23', count: 3, blocked: 1 },
		{ client: '192.168.1.20', count: 1, blocked: 0 },
		{ client: 'fe80::1c2:3ff:fe44:5566', count: 1, blocked: 1 },
	]);
	eq(v.device.lookups, 3);
	eq(v.device.blocked, 1);
	eq(v.device.last.domain, 'www.youtube.com');
	eq(v.device.top_domains, [{ domain: 'www.youtube.com', count: 2 }]);
	eq(v.device.top_blocked, [{ domain: 'doubleclick.net', count: 1 }]);
	eq(v.device.buckets[23].allowed, 2);

	const w = D.ins_view(ins, '7d', null, now, true);

	eq(length(w.buckets), 7);
	eq(w.buckets[6].allowed + w.buckets[6].blocked, 5, 'today');
	eq(w.buckets[5].allowed, 1, 'yesterday');
	eq(w.top_domains[0], { domain: 'www.youtube.com', count: 3 });
	eq(w.device, null);
});

test('statistics: bounded names, devices and days; pruned after 7 days', () => {
	const now = timelocal({ year: 2026, mon: 11, mday: 23, hour: 14, min: 3, sec: 0 });
	const ins = D.ins_state(null);

	for (let i = 0; i < 450; i++)
		D.ins_add(ins, { t: now - 60, client: `10.0.0.${i % 40}`, domain: `d${i}.example`, result: 'allowed' });

	const day = ins.days[D.day_of(now)];

	ok(length(day.q) <= 400, 'names capped');
	ok(length(day.c) <= 32, 'devices capped');

	for (let c, v in day.c)
		ok(length(v.q) <= 40, 'device names capped');

	D.ins_add(ins, { t: now - 8 * 86400, client: '10.0.0.1', domain: 'old.example', result: 'allowed' });
	D.ins_add(ins, { t: now - 2 * 86400, client: '10.0.0.1', domain: 'x.example', result: 'blocked' });
	D.ins_prune(ins, now);
	eq(length(ins.days), 2, 'the 8-day-old day is gone');
	ok(!(`${now - 8 * 86400 - (now - 8 * 86400) % 3600}` in keys(ins.hours)), 'its hour too');
	eq(ins.ch['10.0.0.1'] ? length(ins.ch['10.0.0.1']) : 0, 1, 'per device: the last 24 h only');
	eq(D.ins_view(D.ins_state('garbage'), '24h', null, now, false), {
		enabled: false, range: '24h', buckets: D.ins_view(D.ins_state(null), '24h', null, now, false).buckets,
		lookups: 0, blocked: 0, cached: 0, devices: 0, top_domains: [], top_blocked: [], top_clients: [],
	});
});

done();
