// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.vpn (router/lib/orbo/vpn.uc): server and peer ops, address allocation, peer configs,
// wg-quick import, per-device policy routing and kill switch rules, `wg show` parsing.

'use strict';

import { test, eq, ok, done } from 't';
import * as V from 'orbo.vpn';

function key(c) {
	return sprintf('%s%sA=', c, substr('0123456789012345678901234567890123456789012', 0, 41));
}

const SKEY = key('S'), PKEY = key('P'), CPRIV = key('C'), CPUB = key('Q');

/** Section map with .type/.name/.index from [type, name, values] rows. */
function conf(rows) {
	const out = {};

	for (let i = 0; i < length(rows); i++)
		out[rows[i][1]] = { '.type': rows[i][0], '.name': rows[i][1], '.index': i, ...rows[i][2] };

	return out;
}

function base() {
	return {
		network: conf([
			['interface', 'loopback', { device: 'lo', proto: 'static', ipaddr: '127.0.0.1', netmask: '255.0.0.0' }],
			['interface', 'lan', { device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0' }],
			['interface', 'guest', { device: 'br-lan.40', proto: 'static', ipaddr: '192.168.40.1/24' }],
			['interface', 'wan', { device: 'wan', proto: 'dhcp' }],
		]),
		firewall: conf([
			['zone', 'cfg01', { name: 'lan', network: ['lan'] }],
			['zone', 'cfg02', { name: 'wan', network: ['wan'] }],
		]),
		dhcp: conf([
			['dnsmasq', 'cfg01', {}],
			['host', 'cfg02', { name: 'nas', mac: '00:11:32:8e:4f:02', ip: '192.168.1.10' }],
		]),
		orbo: conf([['orbo', 'main', {}]]),
	};
}

/** Applies builder ops to a config copy (named adds only, as orbo.vpn makes them). */
function apply_ops(cfg, ops) {
	const out = json(sprintf('%J', cfg));

	for (let op in ops) {
		const c = out[op.config] ??= {};

		if (op.op == 'add')
			c[op.name] = { '.type': op.type, '.name': op.name, '.index': length(c), ...op.values };
		else if (op.op == 'set') {
			for (let k, v in op.values)
				if (v == '' || (type(v) == 'array' && !length(v)))
					delete c[op.section][k];
				else
					c[op.section][k] = v;
		}
		else if (op.op == 'delete')
			delete c[op.section];
	}

	return out;
}

function with_server(args) {
	const cfg = base();

	return apply_ops(cfg, V.server_ops(cfg, args ?? { enabled: true }, SKEY));
}

test('is_key / is_host / is_label', () => {
	ok(V.is_key(SKEY));
	ok(!V.is_key('abc'));
	ok(!V.is_key(substr(SKEY, 0, 42) + 'B='), 'last character must carry 4 zero bits');
	ok(V.is_host('orbo-home.duckdns.org') && V.is_host('203.0.113.7') && V.is_host('2001:db8::1'));
	ok(!V.is_host('bad host') && !V.is_host('') && !V.is_host('a;b'));
	ok(V.is_label("Sam's phone") && !V.is_label('  ') && !V.is_label('a\nb'));
});

test('setServer: new server, zone, forwardings, port rule', () => {
	const cfg = base();
	const ops = V.server_ops(cfg, { enabled: true }, SKEY);
	const c = apply_ops(cfg, ops);

	eq(c.network.wg0.proto, 'wireguard');
	eq(c.network.wg0.private_key, SKEY);
	eq(c.network.wg0.listen_port, '51820');
	eq(c.network.wg0.addresses, ['10.8.0.1/24']);
	eq(c.firewall.orbo_vpn.name, 'vpn');
	eq(c.firewall.orbo_vpn.network, ['wg0']);
	eq([c.firewall.orbo_vpn_lan.dest, c.firewall.orbo_vpn_wan.dest], ['lan', 'wan']);
	eq([c.firewall.orbo_vpn_in.dest_port, c.firewall.orbo_vpn_in.proto, c.firewall.orbo_vpn_in.enabled], ['51820', 'udp', null]);

	eq(V.server_of(c), { interface: 'wg0', enabled: true, port: 51820, address: '10.8.0.1', subnet: '10.8.0.0/24', endpoint: null, has_key: true });
	eq(V.server_ops(c, { enabled: true }, key('X')), [], 'same settings stage nothing, key kept');
});

test('setServer: disable, port, subnet, endpoint', () => {
	let c = with_server();
	const ops = V.server_ops(c, { enabled: false, port: 51000, subnet: '10.9.0.0/24', endpoint: 'orbo-home.duckdns.org' }, key('X'));

	ok(!length(filter(ops, (o) => o.values?.private_key != null)), 'existing key is never replaced');
	c = apply_ops(c, ops);
	eq(V.server_of(c), { interface: 'wg0', enabled: false, port: 51000, address: '10.9.0.1', subnet: '10.9.0.0/24', endpoint: 'orbo-home.duckdns.org', has_key: true });
	eq([c.firewall.orbo_vpn_in.enabled, c.firewall.orbo_vpn_in.dest_port], ['0', '51000']);

	c = apply_ops(c, V.server_ops(c, { enabled: true }, null));
	eq([V.server_of(c).enabled, c.firewall.orbo_vpn_in.enabled, c.network.wg0.disabled], [true, null, null]);
});

test('validate_server', () => {
	const c = with_server();

	eq(V.validate_server(base(), { enabled: true }), null);
	eq(V.validate_server(base(), {}), { enabled: 'required' });
	eq(V.validate_server(base(), { enabled: true, port: 70000 }), { port: 'out-of-range' });
	eq(V.validate_server(base(), { enabled: true, subnet: '192.168.1.0/24' }), { subnet: 'not-allowed' }, 'overlaps lan');
	eq(V.validate_server(base(), { enabled: true, subnet: '10.8.0.255/24' }), { subnet: 'bad-value' }, 'broadcast');
	eq(V.validate_server(base(), { enabled: true, subnet: '10.8.0.1' }), { subnet: 'bad-value' }, 'needs a prefix');
	eq(V.validate_server(base(), { enabled: true, endpoint: 'no spaces' }), { endpoint: 'bad-value' });
	eq(V.validate_server(base(), { enabled: true, endpoint: '' }), null, 'empty endpoint clears it');

	const p = V.add_peer_ops(c, { name: 'Phone', access: 'full' }, PKEY);
	const c2 = apply_ops(c, p.ops);

	eq(V.validate_server(c2, { enabled: true, subnet: '10.9.0.1/24' }), { subnet: 'not-allowed' }, 'peers keep their addresses');
	eq(V.validate_server(c2, { enabled: true, subnet: '10.8.0.1/24' }), null);

	const other = base();
	other.network.wg0 = { '.type': 'interface', '.name': 'wg0', proto: 'static' };
	eq(V.validate_server(other, { enabled: true }), { interface: 'exists' });
});

test('peers: add, allocate, rename, access, remove', () => {
	let c = with_server();

	eq(V.validate_peer(base(), { name: 'x' }, true), { server: 'not-found' });
	eq(V.validate_peer(c, {}, true), { name: 'required' });
	eq(V.validate_peer(c, { name: 'x', access: 'some' }, true), { access: 'bad-value' });

	let r = V.add_peer_ops(c, { name: "Sam's phone", access: 'full' }, PKEY);

	eq([r.id, r.address], ['orbo_peer_1', '10.8.0.2']);
	c = apply_ops(c, r.ops);
	eq(c.network.orbo_peer_1, { '.type': 'wireguard_wg0', '.name': 'orbo_peer_1', '.index': 5,
		description: "Sam's phone", public_key: PKEY, allowed_ips: ['10.8.0.2/32'] });

	r = V.add_peer_ops(c, { name: 'Travel laptop', access: 'lan' }, key('L'));
	eq([r.id, r.address], ['orbo_peer_2', '10.8.0.3']);
	c = apply_ops(c, r.ops);
	eq(c.firewall.orbo_lanonly_orbo_peer_2, { '.type': 'rule', '.name': 'orbo_lanonly_orbo_peer_2', '.index': 6,
		name: 'Orbo VPN home only: Travel laptop', src: 'vpn', src_ip: '10.8.0.3', dest: 'wan', target: 'REJECT' });

	eq(map(V.peers_of(c), (p) => [p.id, p.name, p.address, p.access, p.enabled]), [
		['orbo_peer_1', "Sam's phone", '10.8.0.2', 'full', true],
		['orbo_peer_2', 'Travel laptop', '10.8.0.3', 'lan', true],
	]);

	// Remove the first: its address is reused, ids stay unique.
	c = apply_ops(c, V.remove_peer_ops(c, 'orbo_peer_1'));
	r = V.add_peer_ops(c, { name: 'Tablet' }, key('T'));
	eq([r.id, r.address], ['orbo_peer_1', '10.8.0.2']);

	// Rename + access change.
	eq(V.validate_peer(c, { id: 'nope' }, false), { id: 'not-found' });
	c = apply_ops(c, V.update_peer_ops(c, { id: 'orbo_peer_2', name: 'Work laptop', access: 'full' }));
	eq([c.network.orbo_peer_2.description, c.firewall.orbo_lanonly_orbo_peer_2], ['Work laptop', null]);
	c = apply_ops(c, V.update_peer_ops(c, { id: 'orbo_peer_2', access: 'lan', enabled: false }));
	eq([c.firewall.orbo_lanonly_orbo_peer_2.src_ip, c.network.orbo_peer_2.disabled], ['10.8.0.3', '1']);

	// A full /29: 6 hosts, router .1 → 5 peers.
	let s = with_server({ enabled: true, subnet: '10.7.0.1/29' });

	for (let i = 0; i < 5; i++)
		s = apply_ops(s, V.add_peer_ops(s, { name: `p${i}` }, key(chr(65 + i))).ops);

	eq(V.free_address(s), null);
	eq(V.validate_peer(s, { name: 'one more' }, true), { server: 'too-many' });
});

test('peer_config: full tunnel and home only', () => {
	const c = with_server();
	const srv = V.server_of(c);

	eq(V.peer_config(srv, { address: '10.8.0.4', access: 'full' }, PKEY, SKEY, 'orbo-home.duckdns.org', V.lan_subnets(c)), join('\n', [
		'[Interface]', `PrivateKey = ${PKEY}`, 'Address = 10.8.0.4/32', 'DNS = 10.8.0.1', '',
		'[Peer]', `PublicKey = ${SKEY}`, 'Endpoint = orbo-home.duckdns.org:51820', 'AllowedIPs = 0.0.0.0/0, ::/0',
		'PersistentKeepalive = 25', '',
	]));

	const t = V.peer_config(srv, { address: '10.8.0.4', access: 'lan' }, PKEY, SKEY, '2001:db8::1', V.lan_subnets(c));

	ok(index(t, 'AllowedIPs = 10.8.0.0/24, 192.168.1.0/24\n') > 0, t);
	ok(index(t, 'Endpoint = [2001:db8::1]:51820\n') > 0, t);
});

test('dump_parse / peer_info: interface lines (private keys) are skipped', () => {
	const text = join('\n', [
		`wg0\t${SKEY}\t${key('W')}\t51820\toff`,
		`wg0\t${PKEY}\t(none)\t203.0.113.9:4500\t10.8.0.2/32\t1795349940\t1200\t3400\toff`,
		`wg0\t${key('L')}\t(none)\t(none)\t10.8.0.3/32\t0\t0\t0\toff`,
		'',
	]);
	const live = V.dump_parse(text);

	ok(index(sprintf('%J', live), SKEY) < 0, 'no private key in the parsed data');
	eq(live.wg0[PKEY], { endpoint: '203.0.113.9:4500', handshake: 1795349940, rx: 1200, tx: 3400 });

	const p = { id: 'orbo_peer_1', name: 'Phone', address: '10.8.0.2', access: 'full', enabled: true, public_key: PKEY };

	eq(V.peer_info(p, live.wg0, 1795350000), { ...p, connected: true, last_handshake: 1795349940, rx_bytes: 1200, tx_bytes: 3400, remote: '203.0.113.9:4500' });
	eq(V.peer_info(p, live.wg0, 1795350000 + 600).connected, false, 'old handshake');
	eq(V.peer_info({ ...p, public_key: key('L') }, live.wg0, 1795350000), { ...p, public_key: key('L'), connected: false, rx_bytes: 0, tx_bytes: 0 });
});

const OFFICE = join('\n', [
	'# Office VPN, from the provider',
	'[Interface]',
	`PrivateKey = ${CPRIV}`,
	'Address = 10.66.0.7/32, fd66::7/128',
	'DNS = 10.66.0.1',
	'MTU = 1420',
	'PostUp = iptables -A FORWARD -j ACCEPT',
	'',
	'[Peer]',
	`PublicKey = ${CPUB}`,
	`PresharedKey = ${key('K')}`,
	'AllowedIPs = 0.0.0.0/0, ::/0',
	'Endpoint = vpn.office.example:51820',
	'PersistentKeepalive = 15',
]);

test('parse_wgquick', () => {
	const r = V.parse_wgquick(OFFICE);

	eq(r.iface, { addresses: ['10.66.0.7/32', 'fd66::7/128'], dns: ['10.66.0.1'], private_key: CPRIV, mtu: '1420' });
	eq(r.peers, [{ allowed_ips: ['0.0.0.0/0', '::/0'], public_key: CPUB, preshared_key: key('K'), endpoint_host: 'vpn.office.example', endpoint_port: '51820', persistent_keepalive: '15' }]);
	eq(r.ignored, ['PostUp']);

	eq(V.parse_wgquick('').fields, { config: 'required' });
	eq(V.parse_wgquick('hello').fields, { config: 'bad-value', 'config.interface': 'required', 'config.peer': 'required' });
	eq(V.parse_wgquick(`[Interface]\nPrivateKey = nope\n[Peer]\nPublicKey = ${CPUB}\nAllowedIPs = 0.0.0.0/0\nEndpoint = [2001:db8::1]:51820\n`).fields,
		{ 'config.interface.private_key': 'bad-value', 'config.interface.address': 'required' });
	eq(V.parse_wgquick(`[Interface]\nPrivateKey = ${CPRIV}\nAddress = 10.0.0.2\n[Peer]\nPublicKey = ${CPUB}\nAllowedIPs = 0.0.0.0/0\n`).fields,
		{ 'config.peer.endpoint': 'required' });
	eq(V.parse_wgquick(`[Interface]\nPrivateKey = ${CPRIV}\nAddress = 10.0.0.2\n[Peer]\nPublicKey = ${CPUB}\nAllowedIPs = 0.0.0.0/0\nEndpoint = [2001:db8::1]:51820\n`).iface.addresses,
		['10.0.0.2/32'], 'bare address, bracketed IPv6 endpoint');
});

test('clients: import, devices, kill switch, disable, remove', () => {
	let c = base();
	const parsed = V.parse_wgquick(OFFICE);
	let r = V.client_import_ops(c, 'Office VPN', parsed, false);

	eq(r.id, 'orbo_vpnc1');
	c = apply_ops(c, r.ops);

	const i = c.network.orbo_vpnc1;

	eq([i.proto, i.private_key, i.addresses, i.mtu, i.nohostroute, i.disabled], ['wireguard', CPRIV, ['10.66.0.7/32', 'fd66::7/128'], '1420', '1', '1']);
	eq(c.network.orbo_vpnc1_peer1['.type'], 'wireguard_orbo_vpnc1');
	eq([c.network.orbo_vpnc1_peer1.endpoint_host, c.network.orbo_vpnc1_peer1.route_allowed_ips, c.network.orbo_vpnc1_peer1.persistent_keepalive], ['vpn.office.example', '0', '15']);
	eq([c.network.orbo_vpnc1_route.target, c.network.orbo_vpnc1_route.table, c.network.orbo_vpnc1_route.interface], ['0.0.0.0/0', '1001', 'orbo_vpnc1']);
	eq([c.firewall.orbo_vpnc.network, c.firewall.orbo_vpnc.masq, c.firewall.orbo_vpnc_lan.dest], [['orbo_vpnc1'], '1', 'vpnc']);
	eq(V.clients_of(c), [{ id: 'orbo_vpnc1', name: 'Office VPN', enabled: false, endpoint: 'vpn.office.example:51820', public_key: CPUB,
		addresses: ['10.66.0.7/32', 'fd66::7/128'], table: 1001, devices: [] }]);

	// Devices: address from the argument, the static lease, or the DHCP lease.
	eq(V.validate_client(c, { id: 'orbo_vpnc9' }, true), { id: 'not-found' });
	eq(V.resolve_devices(c, 'orbo_vpnc1', [{ mac: 'F0:18:98:4C:9E:10' }], {}).fields, { 'devices.0.ip': 'required' });
	eq(V.resolve_devices(c, 'orbo_vpnc1', [{ mac: 'nope' }, { mac: '00:11:32:8E:4F:02', ip: '1.2.3' }], {}).fields,
		{ 'devices.0.mac': 'bad-value', 'devices.1.ip': 'bad-value' });

	const d = V.resolve_devices(c, 'orbo_vpnc1', [
		{ mac: 'f0:18:98:4c:9e:10', kill_switch: true },
		{ mac: '00:11:32:8E:4F:02', ip: '192.168.1.99', kill_switch: false },
	], { 'f0:18:98:4c:9e:10': '192.168.1.23' });

	eq(d.devices, [
		{ mac: 'F0:18:98:4C:9E:10', ip: '192.168.1.23', kill_switch: true },
		{ mac: '00:11:32:8E:4F:02', ip: '192.168.1.10', kill_switch: false },
	], 'the static lease wins');

	// Devices on a disabled client: pins and the list only, no rules.
	c = apply_ops(c, V.client_update_ops(c, { id: 'orbo_vpnc1' }, d.devices));
	eq(c.orbo.orbo_vpnc1.device, ['F0:18:98:4C:9E:10,192.168.1.23,1', '00:11:32:8E:4F:02,192.168.1.10,0']);
	eq([c.dhcp.orbo_pin_f018984c9e10.ip, c.dhcp.orbo_pin_0011328e4f02], ['192.168.1.23', null], 'the NAS already had a static lease');
	ok(c.network.orbo_vpnc1_tf018984c9e10 == null && c.firewall.orbo_vpnc1_kf018984c9e10 == null, 'no rules while off');

	// On: two ip rules and one firewall rule per device.
	c = apply_ops(c, V.client_update_ops(c, { id: 'orbo_vpnc1', enabled: true }, null));
	eq(c.network.orbo_vpnc1.disabled, null);

	const s = c.network.orbo_vpnc1_sf018984c9e10, t = c.network.orbo_vpnc1_tf018984c9e10;

	eq([s['.type'], s.src, s.lookup, s.suppress_prefixlength, s.priority], ['rule', '192.168.1.23/32', 'main', '0', '900']);
	eq([t.src, t.lookup, t.priority], ['192.168.1.23/32', '1001', '901']);

	const k = c.firewall.orbo_vpnc1_kf018984c9e10;

	eq([k.src, k.src_mac, k.dest, k.target, k.family], ['*', 'F0:18:98:4C:9E:10', 'wan', 'REJECT', null], 'kill switch: any family');
	eq(c.firewall.orbo_vpnc1_k0011328e4f02.family, 'ipv6', 'no kill switch: IPv6 may not bypass the tunnel');

	// Same again: nothing to do.
	eq(V.client_update_ops(c, { id: 'orbo_vpnc1', enabled: true }, d.devices), []);

	// Kill switch off for the laptop, the NAS leaves.
	c = apply_ops(c, V.client_update_ops(c, { id: 'orbo_vpnc1', name: 'Office' }, [{ mac: 'F0:18:98:4C:9E:10', ip: '192.168.1.23', kill_switch: false }]));
	eq(c.firewall.orbo_vpnc1_kf018984c9e10.family, 'ipv6');
	ok(c.network.orbo_vpnc1_s0011328e4f02 == null && c.firewall.orbo_vpnc1_k0011328e4f02 == null, 'NAS rules gone');
	eq([c.orbo.orbo_vpnc1.name, c.network.orbo_vpnc1_peer1.description], ['Office', 'Office']);

	// A device belongs to one client.
	r = V.client_import_ops(c, 'Second', parsed, true);
	eq(r.id, 'orbo_vpnc2');
	c = apply_ops(c, r.ops);
	eq(c.firewall.orbo_vpnc.network, ['orbo_vpnc1', 'orbo_vpnc2']);
	eq(V.resolve_devices(c, 'orbo_vpnc2', [{ mac: 'F0:18:98:4C:9E:10' }], {}).fields, { 'devices.0.mac': 'exists' });

	// Off: rules go, pins and list stay.
	c = apply_ops(c, V.client_update_ops(c, { id: 'orbo_vpnc1', enabled: false }, null));
	ok(c.network.orbo_vpnc1_tf018984c9e10 == null && c.firewall.orbo_vpnc1_kf018984c9e10 == null);
	ok(c.dhcp.orbo_pin_f018984c9e10 != null);

	// Remove both: everything Orbo made goes.
	c = apply_ops(c, V.client_remove_ops(c, 'orbo_vpnc1'));
	eq(c.firewall.orbo_vpnc.network, ['orbo_vpnc2']);
	c = apply_ops(c, V.client_remove_ops(c, 'orbo_vpnc2'));

	const left = [];

	for (let cn in ['network', 'firewall', 'dhcp', 'orbo'])
		for (let n in keys(c[cn]))
			if (match(n, /^orbo_(vpnc|pin)/))
				push(left, `${cn}.${n}`);

	eq(left, []);
	eq(sort(keys(c.network)), sort(keys(base().network)));
});

test('clients: at most 8', () => {
	let c = base();
	const parsed = V.parse_wgquick(OFFICE);

	for (let n = 1; n <= 8; n++)
		c = apply_ops(c, V.client_import_ops(c, `c${n}`, parsed, false).ops);

	eq(V.free_client_id(c), null);
});

done();
