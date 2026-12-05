// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Unit tests of 'orbo.portal' (#185).

'use strict';

import { test, eq, ok, done } from 't';
import * as P from 'orbo.portal';

const URL = 'http://check.example/generate_204';

test('check URL: plain HTTP only, default otherwise', () => {
	eq(P.parse_url(URL), { host: 'check.example', port: 80, path: '/generate_204' });
	eq(P.parse_url('http://10.0.3.2:8080'), { host: '10.0.3.2', port: 8080, path: '/' });

	for (let bad in [null, '', 'https://a.example/', 'http://a b/', 'http://a/\r\nX: y', 'http://a:99999/', 'file:///etc/passwd'])
		eq(P.parse_url(bad), null, `${bad}`);

	eq(P.check_url({}), P.DEFAULT_URL);
	eq(P.check_url({ orbo: { portal: { url: 'https://a.example/' } } }), P.DEFAULT_URL);
	eq(P.check_url({ orbo: { portal: { url: URL } } }), URL);
	ok(P.parse_url(P.DEFAULT_URL));
});

test('redirect targets: absolute, relative, and nothing but http(s)', () => {
	eq(P.resolve_location(' https://login.example/x?mac=1\r', URL), 'https://login.example/x?mac=1');
	eq(P.resolve_location('//login.example/x', URL), 'http://login.example/x');
	eq(P.resolve_location('/login', 'http://10.0.3.2:8080/a'), 'http://10.0.3.2:8080/login');

	for (let bad in ['javascript:alert(1)', 'data:text/html,x', 'login.html', '', 'http://a/"><script>', 'http://a/ b', 'http:///x'])
		eq(P.resolve_location(bad, URL), null, bad);
});

test('classify', () => {
	eq(P.classify('HTTP/1.1 204 No Content\r\n\r\n', URL), { state: 'online' });
	eq(P.classify('HTTP/1.0 302 Found\r\nlocation: https://p.example/\r\n\r\n', URL), { state: 'portal', url: 'https://p.example/' });
	eq(P.classify('HTTP/1.1 302 Found\r\nLocation: javascript:alert(1)\r\n\r\n', URL), { state: 'portal', url: URL });
	eq(P.classify('HTTP/1.1 302 Found\r\n\r\nLocation: http://body.example/', URL), { state: 'portal', url: URL }, 'headers only');
	eq(P.classify('HTTP/1.1 200 OK\r\n\r\n<html>', URL), { state: 'portal', url: URL });
	eq(P.classify('HTTP/1.1 511 Network Authentication Required\r\n\r\n', URL), { state: 'portal', url: URL });
	eq(P.classify('HTTP/1.1 503 Unavailable\r\n\r\n', URL), { state: 'offline', reason: 'server-error' });
	eq(P.classify(null, URL), { state: 'offline', reason: 'no-answer' });
	eq(P.classify('SSH-2.0-x\r\n', URL), { state: 'offline', reason: 'no-answer' });
});

test('DNS: query bytes; CNAME then A; wrong id, errors and truncated packets', () => {
	const q = P.dns_query(0x1234, 'a.bc');

	eq(q, chr(0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 97, 2, 98, 99, 0, 0, 1, 0, 1));
	eq(P.dns_query(1, 'a..b'), null);

	const head = (flags) => chr(0x12, 0x34, 0x81, flags, 0, 1, 0, 2, 0, 0, 0, 0) + substr(q, 12);
	const cname = chr(0xc0, 12, 0, 5, 0, 1, 0, 0, 0, 9, 0, 3, 1, 120, 0);
	const a = chr(0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 9, 0, 4, 10, 0, 0, 254);
	const full = head(0x80) + cname + a;

	eq(P.dns_answer(full, 0x1234), '10.0.0.254');
	eq(P.dns_answer(full, 0x1235), null);
	eq(P.dns_answer(head(0x83) + cname + a, 0x1234), null, 'NXDOMAIN');
	eq(P.dns_answer(null, 0x1234), null);

	for (let n = 0; n < length(full); n++)
		eq(P.dns_answer(substr(full, 0, n), 0x1234), null, `cut at ${n}`);
});

test('uplink: device, gateway and IPv4 DNS servers, the gateway as a fallback', () => {
	const i = { interface: 'wwan', up: true, l3_device: 'phy0-sta0', 'dns-server': ['fd00::1', '10.0.0.1'], route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.0.0.254' }] };

	eq(P.uplink({ interface: [i] }), { device: 'phy0-sta0', dns: ['10.0.0.1'], gateway: '10.0.0.254' });
	eq(P.uplink({ interface: [{ ...i, 'dns-server': [] }] }).dns, ['10.0.0.254']);
	eq(P.uplink({ interface: [{ ...i, up: false }] }), null);
	eq(P.uplink({ interface: [{ ...i, l3_device: 'x;reboot' }] }), null);
	eq(P.uplink(null), null);
});

test('caller: the newest connection with a known MAC, over IPv4 or IPv6', () => {
	const arp = { '192.168.1.5': { mac: 'aa:bb:cc:00:00:05', dev: 'br-lan' } };
	const n6 = P.neigh6('fd00::5 dev br-lan lladdr aa:bb:cc:00:00:06 REACHABLE\nfd00::9 dev br-lan FAILED\n');

	eq(P.caller([{ ip: '192.168.1.5', inode: 1 }, { ip: '10.9.9.9', inode: 7 }], arp, n6), { ip: '192.168.1.5', mac: 'aa:bb:cc:00:00:05' });
	eq(P.caller([{ ip: '192.168.1.5', inode: 1 }, { ip: 'fd00:0:0:0:0:0:0:5', inode: 2 }], arp, n6), { ip: 'fd00:0:0:0:0:0:0:5', mac: 'aa:bb:cc:00:00:06' });
	eq(P.caller([], arp, n6), null);
});

test('routing: before the VPN rules, with and without a gateway', () => {
	const r = P.route_command({ device: 'phy0-sta0', gateway: '10.0.0.1' });

	ok(index(r, 'default via 10.0.0.1 dev phy0-sta0 onlink table 790') > 0);
	ok(index(r, 'lookup main suppress_prefixlength 0 priority 790') > 0);
	ok(index(r, 'lookup 790 priority 791') > 0);
	ok(index(P.route_command({ device: 'phy0-sta0' }), 'default dev phy0-sta0 table 790') > 0);
	ok(index(P.nft_ruleset('10.0.0.1'), 'dnat ip to 10.0.0.1') > 0);
	// nft keywords (`mark`) cannot name a chain; only QEMU runs the real parser.
	for (let m in match(P.nft_ruleset('10.0.0.1'), /chain (inet orbo_portal )?([a-z_]+)/g))
		ok(index(m[2], 'portal_') == 0, m[2]);
});

/* ── automatic check (#291) ─────────────────────────────────────────── */

test('failing: mwan3 offline, or the last two recent samples lost every ping', () => {
	const now = 10000;

	eq(P.failing([], 'offline', now), true);
	eq(P.failing([{ t: now - 120, loss: 100 }, { t: now - 60, loss: 100 }], 'online', now), true);
	eq(P.failing([{ t: now - 120, loss: 100 }, { t: now - 60, loss: 40 }], '', now), false);
	eq(P.failing([{ t: now - 60, loss: 100 }], '', now), false, 'one minute is not enough');
	eq(P.failing([{ t: now - 900, loss: 100 }, { t: now - 840, loss: 100 }], '', now), false, 'old samples');
	eq(P.failing(null, null, now), false);
});

test('auto_step: check when the failure starts, then at most every 30 min', () => {
	const f = { ssid: 'Hotel', up: true, failing: true };
	let s = P.auto_step(null, f, 1000);

	eq(s, { next: { t: 1000, failing: true, ssid: 'Hotel', since: 1000 }, check: true });

	let r = P.auto_record(s.next, { state: 'portal', url: 'http://p.example/' }, 1005);

	eq(r, { next: { t: 1000, failing: true, ssid: 'Hotel', since: 1000, at: 1005, state: 'portal', url: 'http://p.example/' }, found: true });
	eq(P.auto_record(r.next, { state: 'portal', url: 'http://p.example/' }, 3000).found, false, 'already known');

	s = P.auto_step(r.next, f, 1060);
	eq([s.check, s.next.since, s.next.state], [false, 1000, 'portal']);
	eq(P.auto_step(r.next, f, 1005 + P.AUTO_RECHECK).check, true);

	// Back online, then failing again soon after a check: wait; later: at once.
	const ok_ = P.auto_step(r.next, { ...f, failing: false }, 1200).next;

	eq([ok_.failing, ok_.since, ok_.state], [false, null, 'portal']);
	eq(P.auto_step(ok_, f, 1260).check, false, 'checked 255 s ago');
	eq(P.auto_step(ok_, f, 1005 + P.AUTO_GAP).check, true);

	// Another network: its own state. No Wi-Fi uplink or down: never failing.
	eq(P.auto_step(r.next, { ...f, ssid: 'Cafe' }, 1100), { next: { t: 1100, failing: true, ssid: 'Cafe', since: 1100 }, check: true });
	eq(P.auto_step(r.next, { ssid: null, up: true, failing: true }, 1100), { next: { t: 1100, failing: false }, check: false });
	eq(P.auto_step(null, { ...f, up: false }, 1100).check, false);
});

test('auto_view: what orbo.wan portalWatch answers', () => {
	const st = { t: 1000, failing: true, ssid: 'Hotel', since: 900, at: 950, state: 'offline', reason: 'no-answer' };

	eq(P.auto_view(st, 1060), { failing: true, ssid: 'Hotel', since: 900, check: { at: 950, state: 'offline', reason: 'no-answer' } });
	eq(P.auto_view(st, 1000 + P.AUTO_STALE + 1), { failing: false, ssid: 'Hotel', check: { at: 950, state: 'offline', reason: 'no-answer' } });
	eq(P.auto_view(null, 1000), { failing: false });
});

done();
