// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// dns (#56): drives router/ucode/orbo-dns.uc against the fake rpcd (stubs/fakerpcd.uc), with the
// real orbo.apply plugin behind it: status from UCI + the cron job's RAM files + dnsmasq metrics,
// the query log, and every write staging through orbo.apply (label "DNS", validation, no-ops).

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;

const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const DIR = '/tmp/orbo/dns';

function router() {
	const F = make();

	F.committed = {
		dhcp: {
			cfg01411c: { '.type': 'dnsmasq', domain: 'lan', serversfile: '/tmp/dnsmasq.cfg01411c.d/.orbo-blocklist.servers' },
			lan: { '.type': 'dhcp', interface: 'lan' },
		},
		orbo: {
			main: { '.type': 'orbo' },
			dns: { '.type': 'dns', filtering: '1', schedule: 'daily', update_at: '04:12', allow: ['shop.example.com'] },
			dnsl_oisd: { '.type': 'dns_list', name: 'OISD basic', url: 'https://big.oisd.nl/domainswild', enabled: '1' },
			dnsl_tv: { '.type': 'dns_list', name: 'Smart TV', url: 'https://example.org/tv.txt', enabled: '0' },
		},
		'https-dns-proxy': {
			config: { '.type': 'main', dnsmasq_config_update: '-', force_dns: '0', heartbeat_domain: '-' },
		},
	};
	F.metrics = { dns_queries_forwarded: 900, dns_local_answered: 100, dns_auth_answered: 0, dns_stale_answered: 0 };
	F.files[`${DIR}/lists.json`] = sprintf('%J', {
		dnsl_oisd: { url: 'https://big.oisd.nl/domainswild', status: 'ok', domains: 182431, bytes: 4000000, updated_at: F.wall - 3600, checked_at: F.wall - 3600 },
	});
	F.files[`${DIR}/state.json`] = sprintf('%J', { main: { domains: 182430, capped: false } });
	F.files[`${DIR}/stats.json`] = sprintf('%J', { day: null, queries: 0 });
	F.files['/etc/crontabs/root'] = '* * * * * /usr/libexec/orbo-dns tick\n';
	F.files['/etc/init.d/https-dns-proxy'] = '#!/bin/sh\n';

	return F;
}

global.FAKE = router();

const dir = sourcepath(0, true) + '/../../ucode/';
const apply = loadfile(dir + 'orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + 'orbo-dns.uc')()['orbo.dns'];

function reset() {
	global.FAKE = router();
	global.FAKE.serve('orbo.apply', apply);
}

function filter_args(args, declared) {
	const out = {};

	for (let k in keys(args))
		if (k in declared)
			out[k] = args[k];

	return out;
}

function call(method, args, sid) {
	const replies = [];
	// Like rpcd: only the declared arguments reach the plugin, the ones not sent stay absent.
	const declared = api[method].args ?? {};
	const req = {
		args: filter_args(args ?? {}, declared),
		reply: (data, code) => {
			if (length(replies))
				die('Reply has already been sent');

			push(replies, { code: code ?? 0, data });
		},
		defer: () => 'deferred',
	};

	if (sid)
		req.args.ubus_rpc_session = sid;

	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

test('signature', () => {
	eq(sort(keys(api)), ['log', 'setFiltering', 'setGroup', 'setLists', 'setUpstream', 'stats', 'status', 'update']);
	// rpcd drops undeclared arguments: every key setFiltering reads must be declared.
	eq(sort(keys(api.setFiltering.args)), ['allow', 'enabled', 'query_log', 'rebind_protection', 'schedule', 'update_at']);
});

test('status: settings, lists with their state, upstream, counters', () => {
	reset();

	const s = call('status', {}, A).data;

	eq([s.filtering, s.schedule, s.update_at, s.allow, s.domains, s.capped, s.cron, s.query_log, s.rebind_protection],
		[true, 'daily', '04:12', ['shop.example.com'], 182430, false, true, false, true]);
	eq(s.lists, [
		{ id: 'dnsl_oisd', name: 'OISD basic', url: 'https://big.oisd.nl/domainswild', enabled: true, domains: 182431, status: 'ok', updated_at: global.FAKE.wall - 3600, checked_at: global.FAKE.wall - 3600 },
		{ id: 'dnsl_tv', name: 'Smart TV', url: 'https://example.org/tv.txt', enabled: false, domains: 0, status: 'off' },
	]);
	eq(s.upstream, { mode: 'provider', servers: [], doh: [], doh_available: true, doh_running: false });
	eq([s.stats.source, s.stats.blocked], ['dnsmasq', null]);
	eq(s.last_update, global.FAKE.wall - 3600);
	ok(s.next_update > global.FAKE.wall);
	eq([s.updating, s.queued], [false, false]);
});

test('update queues a run of the cron job', () => {
	reset();
	eq(call('update', {}, A).data, { queued: true });
	ok(global.FAKE.files[`${DIR}/request`] != null);
	eq(call('status', {}, A).data.queued, true);
});

test('log: newest first, limit checked', () => {
	reset();
	global.FAKE.files[`${DIR}/log.json`] = sprintf('%J', {
		entries: [
			{ t: 1, client: '192.168.1.2', type: 'A', domain: 'a.example', result: 'allowed' },
			{ t: 2, client: '192.168.1.3', type: 'A', domain: 'ads.example', result: 'blocked' },
		],
		top: { 'ads.example': { n: 1, by: { '192.168.1.3': 1 } } },
		pending: {},
	});

	const r = call('log', { limit: 0 }, A).data;

	eq(r, {
		enabled: false,
		entries: [
			{ t: 2, client: '192.168.1.3', type: 'A', domain: 'ads.example', result: 'blocked' },
			{ t: 1, client: '192.168.1.2', type: 'A', domain: 'a.example', result: 'allowed' },
		],
		top_blocked: [{ domain: 'ads.example', count: 1, client: '192.168.1.3' }],
	});
	eq(call('log', { limit: 999 }, A).code, UBUS_STATUS_INVALID_ARGUMENT);
});

test('setUpstream: encrypted stages dhcp + https-dns-proxy as one "DNS" change set', () => {
	reset();

	const r = call('setUpstream', { mode: 'encrypted', servers: [], doh: [{ id: 'quad9' }] }, A);

	eq(r.code, 0);
	eq(r.data.state, 'staged');

	const d = global.FAKE.delta[A];

	eq(d.dhcp, [['set', 'cfg01411c', 'noresolv', '1'], ['set', 'cfg01411c', 'server', ['127.0.0.1#5053']]]);
	eq(d['https-dns-proxy'][0], ['set', 'orbo_doh1', 'https-dns-proxy']);

	// The session now reads encrypted.
	eq(call('status', {}, A).data.upstream.doh[0].id, 'quad9');
	eq(call('status', {}, A).data.upstream.mode, 'encrypted');
});

test('setUpstream: invalid → nothing staged; needs a session', () => {
	reset();

	const r = call('setUpstream', { mode: 'custom', servers: ['999.1.1.1'], doh: [] }, A);

	eq(r.code, UBUS_STATUS_INVALID_ARGUMENT);
	eq(r.data.error.fields, { 'servers.0': 'bad-value' });
	eq(global.FAKE.delta[A], null);
	eq(call('setUpstream', { mode: 'provider' }).data.error.fields, { ubus_rpc_session: 'required' });
});

test('setFiltering: only the keys sent; off removes Orbo\'s servers-file', () => {
	reset();

	const r = call('setFiltering', { enabled: false }, A);

	eq(r.code, 0);
	eq(global.FAKE.delta[A], {
		orbo: [['set', 'dns', 'filtering', '0']],
		dhcp: [['remove', 'cfg01411c', 'serversfile']],	// #245: '' means unset, staged as a delete
	});
});

test('setFiltering: a no-op answers the apply status without staging', () => {
	reset();

	const r = call('setFiltering', { enabled: true, schedule: 'daily' }, A);

	eq(r.code, 0);
	eq(r.data.state, 'idle');
	eq(global.FAKE.delta[A], null);
});

test('setLists and setGroup stage orbo sections', () => {
	reset();

	let r = call('setLists', { lists: [
		{ id: 'dnsl_oisd', name: 'OISD basic', url: 'https://big.oisd.nl/domainswild', enabled: true },
		{ name: 'Local test', url: 'http://127.0.0.1:18080/list.txt', enabled: true },
	] }, A);

	eq(r.code, 0);
	eq(global.FAKE.delta[A].orbo, [
		['remove', 'dnsl_tv'],
		['set', 'dnsl_local_test', 'dns_list'],
		['set', 'dnsl_local_test', 'name', 'Local test'],
		['set', 'dnsl_local_test', 'url', 'http://127.0.0.1:18080/list.txt'],
		['set', 'dnsl_local_test', 'enabled', '1'],
	]);

	r = call('setGroup', { tag: 'kids', lists: ['dnsl_local_test'] }, A);
	eq(r.code, 0);
	eq(call('status', {}, A).data.groups, [{ tag: 'kids', lists: ['dnsl_local_test'], domains: 0 }]);
	eq(call('setGroup', { tag: 'kids', lists: ['nope'] }, A).data.error.fields, { 'lists.0': 'not-found' });
});

done();
