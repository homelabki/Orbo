// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// tailscale (#209): orbo.tailscale (router/lib/orbo/tailscale.uc): `tailscale status --json` and
// `tailscale debug prefs` parsing, auth keys and login URLs, `tailscale set` arguments, the
// firewall zone and what counts as a zone set up by hand.

'use strict';

import { test, eq, ok, done } from 't';
import * as T from 'orbo.tailscale';
import { sh_quote } from 'orbo.files';

const STATUS = {
	Version: '1.86.2-tb2a1e6f4e-gd3d0e3b9f',
	TUN: true,
	BackendState: 'Running',
	AuthURL: '',
	TailscaleIPs: ['100.101.102.103', 'fd7a:115c:a1e0::a01:2b03'],
	Self: {
		ID: 'nSelf1', HostName: 'orbo-home', DNSName: 'orbo-home.tail1234.ts.net.', OS: 'linux',
		TailscaleIPs: ['100.101.102.103', 'fd7a:115c:a1e0::a01:2b03'],
		AllowedIPs: ['100.101.102.103/32', 'fd7a:115c:a1e0::a01:2b03/128', '192.168.1.0/24', '0.0.0.0/0', '::/0'],
		PrimaryRoutes: ['192.168.1.0/24'],
		Online: true, KeyExpiry: '2027-06-01T08:00:00Z',
	},
	Health: ['Some peers are advertising routes but --accept-routes is false'],
	MagicDNSSuffix: 'tail1234.ts.net',
	CurrentTailnet: { Name: 'maple@example.com', MagicDNSSuffix: 'tail1234.ts.net', MagicDNSEnabled: true },
	Peer: {
		'nodekey:aaa': {
			ID: 'nPhone', HostName: 'pixel-9', DNSName: 'pixel-9.tail1234.ts.net.', OS: 'android',
			TailscaleIPs: ['100.64.0.2'], Online: false, LastSeen: '2026-12-03T09:30:00.5+01:00',
			ExitNode: false, ExitNodeOption: false, RxBytes: 1200, TxBytes: 3400,
		},
		'nodekey:bbb': {
			ID: 'nLaptop', HostName: 'work-laptop', DNSName: 'work-laptop.tail1234.ts.net.', OS: 'macOS',
			TailscaleIPs: ['100.64.0.3'], Online: true, LastSeen: '0001-01-01T00:00:00Z',
			ExitNode: true, ExitNodeOption: true, PrimaryRoutes: ['10.0.0.0/24', '0.0.0.0/0'],
		},
		'nodekey:ccc': { HostName: '', DNSName: 'nas.tail1234.ts.net.', TailscaleIPs: 'bad', Online: true },
	},
};

test('status: self, tailnet, peers (online first, then by name)', () => {
	const s = T.parse_status(sprintf('%J', STATUS));

	eq(s.state, 'running');
	eq(s.version, '1.86.2');
	eq(s.tailnet, 'maple@example.com');
	eq(s.hostname, 'orbo-home');
	eq(s.dns_name, 'orbo-home.tail1234.ts.net');
	eq(s.ips, ['100.101.102.103', 'fd7a:115c:a1e0::a01:2b03']);
	eq(s.online, true);
	eq(s.key_expiry, 1811836800);
	eq(s.auth_url, null, 'empty AuthURL left out');
	eq(length(s.health), 1);
	eq(map(s.peers, (p) => p.name), ['nas', 'work-laptop', 'pixel-9']);
	eq(s.peers[1], {
		id: 'nLaptop', name: 'work-laptop', ips: ['100.64.0.3'], online: true, exit_node: true,
		exit_node_option: true, rx: 0, tx: 0, routes: ['10.0.0.0/24'], dns_name: 'work-laptop.tail1234.ts.net', os: 'macOS',
	});
	// 09:30:00 at +01:00 = 08:30:00Z
	eq(s.peers[2].last_seen, 1796286600);
	eq(s.peers[0].id, 'nodekey:ccc', 'no ID: the map key');
	eq(s.peers[0].ips, []);
});

test('status: login states and URLs', () => {
	const s = T.parse_status(sprintf('%J', { BackendState: 'NeedsLogin', AuthURL: 'https://login.tailscale.com/a/1b2c3d4e', Self: {} }));

	eq(s.state, 'needs-login');
	eq(s.auth_url, 'https://login.tailscale.com/a/1b2c3d4e');
	eq(s.peers, []);
	eq(T.parse_status(sprintf('%J', { BackendState: 'NeedsLogin', AuthURL: 'javascript:alert(1)' })).auth_url, null);
	eq(T.parse_status(sprintf('%J', { BackendState: 'NeedsLogin', AuthURL: 'https://x.example/a b' })).auth_url, null);
	eq(T.parse_status(sprintf('%J', { BackendState: 'NeedsMachineAuth' })).state, 'needs-approval');
	eq(T.parse_status(sprintf('%J', { BackendState: 'Stopped' })).state, 'stopped');
	eq(T.parse_status(sprintf('%J', { BackendState: 'NoState' })).state, 'starting');
	eq(T.parse_status(sprintf('%J', { BackendState: 'Weird' })).state, 'unknown');
	eq(T.parse_status('failed to connect to local tailscaled'), null);
	eq(T.parse_status('[]'), null);
	eq(T.parse_status(null), null);
	eq(T.url_in_log('\nTo authenticate, visit:\n\n\thttps://login.tailscale.com/a/abc123\n\n'), 'https://login.tailscale.com/a/abc123');
	eq(T.url_in_log('backend error: no route'), null);
});

test('times', () => {
	eq(T.iso_time('1970-01-02T00:00:00Z'), null, 'before 1971');
	eq(T.iso_time('2026-12-03T10:00:00Z'), 1796292000);
	eq(T.iso_time('2026-12-03T10:00:00-02:30'), 1796292000 + 9000);
	eq(T.iso_time('2024-02-29T00:00:00Z'), 1709164800, 'leap day');
	eq(T.iso_time('0001-01-01T00:00:00Z'), null);
	eq(T.iso_time('yesterday'), null);
	eq(T.iso_time(5), null);
});

test('prefs and approval', () => {
	const p = T.parse_prefs(sprintf('%J', { RouteAll: true, AdvertiseRoutes: ['192.168.1.0/24', '0.0.0.0/0', '::/0'], WantRunning: true }));

	eq(p, { exit_node: true, lan_routes: true, accept_routes: true, routes: ['192.168.1.0/24'] });
	eq(T.parse_prefs(sprintf('%J', { RouteAll: false, AdvertiseRoutes: null })), { exit_node: false, lan_routes: false, accept_routes: false, routes: [] });
	eq(T.parse_prefs('not json'), null);

	const st = T.parse_status(sprintf('%J', STATUS));

	eq(T.approved(st, p), { exit_node: true, lan_routes: true });
	eq(T.approved({ allowed_ips: [], primary_routes: [] }, p), { exit_node: false, lan_routes: false });
	eq(T.approved(null, null), { exit_node: false, lan_routes: false });
});

test('auth keys', () => {
	ok(T.is_auth_key('tskey-auth-' + 'kAbC123CNTRL-0123456789abcdef' /* fake key, split so secret scanning ignores it */));
	ok(!T.is_auth_key('tskey-'));
	ok(!T.is_auth_key("tskey-auth-x'; reboot; '"));
	ok(!T.is_auth_key('tskey-auth-abc def ghi'));
	ok(!T.is_auth_key(42));
});

const CFG = {
	network: {
		lan: { '.type': 'interface', '.name': 'lan', '.index': 1, device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0' },
		iot: { '.type': 'interface', '.name': 'iot', '.index': 2, proto: 'static', ipaddr: ['10.10.0.1/23'] },
		wan: { '.type': 'interface', '.name': 'wan', '.index': 3, proto: 'dhcp' },
	},
	firewall: {
		cfg01: { '.type': 'zone', '.name': 'cfg01', '.index': 1, name: 'lan', network: ['lan', 'iot'] },
		cfg02: { '.type': 'zone', '.name': 'cfg02', '.index': 2, name: 'wan', network: ['wan'] },
	},
};

test('options: LAN subnets, validation, set arguments', () => {
	eq(T.lan_subnets(CFG), ['192.168.1.0/24', '10.10.0.0/23']);
	eq(T.lan_subnets({ network: { lan: { '.type': 'interface', ipaddr: '192.168.8.1/24' } } }), ['192.168.8.0/24'], 'no lan zone: the lan interface');
	eq(T.options_issues({}), { options: 'required' });
	eq(T.options_issues({ exit_node: 'yes' }), { exit_node: 'bad-value' });
	eq(T.options_issues({ accept_routes: false }), null);

	const o = T.merged_options({ exit_node: true, lan_routes: false, accept_routes: true }, { lan_routes: true, accept_routes: false });

	eq(o, { exit_node: true, lan_routes: true, accept_routes: false });
	eq(T.set_args(o, ['192.168.1.0/24', '10.10.0.0/23']), ['--advertise-exit-node=true', '--advertise-routes=192.168.1.0/24,10.10.0.0/23', '--accept-routes=false']);
	eq(T.set_args({ exit_node: false, lan_routes: false, accept_routes: true }, ['192.168.1.0/24']), ['--advertise-exit-node=false', '--advertise-routes=', '--accept-routes=true']);
	eq(sh_quote("a'b"), "'a'\\''b'");
});

test('accept routes: a peer route over the LAN is refused', () => {
	const peers = [{ name: 'cabin', routes: ['192.168.50.0/24'] }, { name: 'office', routes: ['192.168.0.0/16'] }];

	eq(T.lan_overlap(peers, ['192.168.1.0/24']), { peer: 'office', route: '192.168.0.0/16', subnet: '192.168.1.0/24' });
	eq(T.lan_overlap([peers[0]], ['192.168.1.0/24']), null);
	eq(T.lan_overlap([{ name: 'v6', routes: ['fd00::/8'] }], ['192.168.1.0/24']), null);
	eq(T.lan_overlap(null, ['192.168.1.0/24']), null);
});

test('firewall: Orbo zone, zone set up by hand, ops', () => {
	eq(T.firewall_state(CFG), 'none');

	const ops = T.firewall_ops(CFG, true);

	eq(ops[0], { op: 'add', config: 'network', type: 'interface', name: 'orbo_ts', values: { proto: 'none', device: 'tailscale0' } });
	eq(ops[1], { op: 'add', config: 'firewall', type: 'zone', name: 'orbo_ts', values: {
		name: 'tailscale', network: ['orbo_ts'], input: 'ACCEPT', output: 'ACCEPT', forward: 'ACCEPT', masq: '1', mtu_fix: '1' } });
	eq(map(slice(ops, 2), (o) => [o.name, o.values.src, o.values.dest]), [
		['orbo_ts_lan', 'tailscale', 'lan'], ['orbo_lan_ts', 'lan', 'tailscale'], ['orbo_ts_wan', 'tailscale', 'wan']]);
	eq(T.firewall_ops(CFG, false), [], 'nothing to remove');

	const on = { network: { ...CFG.network, orbo_ts: { '.type': 'interface', '.name': 'orbo_ts', proto: 'none', device: 'tailscale0' } }, firewall: { ...CFG.firewall,
		orbo_ts: { '.type': 'zone', '.name': 'orbo_ts', '.index': 3, name: 'tailscale', network: ['orbo_ts'], input: 'ACCEPT', output: 'ACCEPT', forward: 'ACCEPT', masq: '1', mtu_fix: '1' },
		orbo_ts_lan: { '.type': 'forwarding', '.name': 'orbo_ts_lan', src: 'tailscale', dest: 'lan' },
	} };

	eq(T.firewall_state(on), 'orbo');
	eq(length(T.firewall_ops(on, true)), 2, 'only the missing forwardings');
	eq(map(T.firewall_ops(on, false), (o) => [o.config, o.op, o.section]), [['firewall', 'delete', 'orbo_ts'], ['firewall', 'delete', 'orbo_ts_lan'], ['network', 'delete', 'orbo_ts']]);

	// The OpenWrt wiki's setup: an interface on tailscale0 in a zone of its own.
	const wiki = { network: { ...CFG.network, tailscale: { '.type': 'interface', proto: 'none', device: 'tailscale0' } },
		firewall: { ...CFG.firewall, z: { '.type': 'zone', '.index': 4, name: 'ts', network: ['tailscale'] } } };

	eq(T.firewall_state(wiki), 'custom');
	eq(T.firewall_state({ firewall: { z: { '.type': 'zone', name: 'tailscale' } } }), 'custom');
	eq(T.firewall_state({ firewall: { z: { '.type': 'zone', name: 'vpn', device: 'tailscale0' } } }), 'custom');
});

test('LocalAPI: request and responses (length, chunked, until the end)', () => {
	ok(index(T.localapi_request('status'), 'GET /localapi/v0/status HTTP/1.1\r\n') == 0);
	ok(index(T.localapi_request('status'), 'Connection: close\r\n\r\n') > 0);
	eq(T.http_body('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}xx'), { status: 200, body: '{}' });
	eq(T.http_body('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{"a"\r\n3;x=y\r\n:1}\r\n0\r\n\r\n'), { status: 200, body: '{"a":1}' });
	eq(T.http_body('HTTP/1.1 403 Forbidden\r\n\r\nno'), { status: 403, body: 'no' });
	eq(T.http_body('HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nshort'), null, 'cut short');
	eq(T.http_body('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n'), null);
	eq(T.http_body('garbage'), null);
	eq(T.http_body(null), null);
});

done();
