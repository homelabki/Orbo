#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/vpn.uc`, exit 0 = pass.
//
// orbo.vpn (#54) against the real rpcd, netifd, fw4 and wireguard-tools:
//   1. setServer stages wg0 with a key made by `wg genkey`; diff and status never show it
//   2. addPeer: two peers, one-time configs (full tunnel, home only), addresses from 10.8.0.0/24;
//      renewPeer gives the second one a new key pair (#52)
//   3. importClient: the first peer's config pointed at 127.0.0.1 (a loopback tunnel to wg0),
//      updateClient routes a LAN address through it with the kill switch on
//   4. apply → keep: wg0 and the client come up, wg has the peers, ip rules and table 1001 are
//      there, fw4 has the kill-switch reject for the device's MAC
//   4b. kill switch (#53): a test device in a network namespace on br-lan, with the routed MAC and
//      address, cannot reach the internet while the tunnel is down; a device not on the VPN can
//   5. everything is removed again (apply → keep) so later tests see the stock config.

import * as ubus from 'ubus';
import { popen } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function session() {
	const sid = conn.call('session', 'create', { timeout: 600 }).ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.vpn', '*']] });
	return sid;
}

const vpn = (sid, method, args) => conn.call('orbo.vpn', method, { ...(args ?? {}), ubus_rpc_session: sid });
const apply = (sid, method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });

function sh(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r');
	const out = p.read('all');

	p.close();
	return out ?? '';
}

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

function conf_value(text, k) {
	const m = match(text ?? '', regexp(`(^|\n)${k} = ([^\n]+)`));

	return m?.[2];
}

const A = session();

// dnsmasq restarts (procd stops respawning an instance after 5 quick exits): keep a trace of them, so
// a DNS outage in the tests after this one can be traced back.
const DNSMASQ_LOG = "logread | grep -E 'dnsmasq\\[[0-9]+\\]: (started|exiting)|crash loop|jail' | tail -n 30";
printf('note dnsmasq before: %s\n', trim(sh('pidof dnsmasq')) || 'NOT running');
printf('%s\n', sh(DNSMASQ_LOG));
const has = (v, s) => s != null && index(sprintf('%J', v), s) >= 0;
const sections_before = sort(keys(conn.call('uci', 'get', { config: 'network' })?.values ?? {}));
const fw_before = sort(keys(conn.call('uci', 'get', { config: 'firewall' })?.values ?? {}));

check('wireguard-tools installed', index(sh('wg --version'), 'wireguard-tools') >= 0, sh('wg --version'));
check('netifd knows the wireguard protocol (the package restarts netifd when it was missing)',
	conn.call('network', 'get_proto_handlers')?.wireguard != null, keys(conn.call('network', 'get_proto_handlers') ?? {}));

let st = vpn(A, 'status');

check('status: no server on a stock image', st?.server == null && length(st?.peers) == 0 && length(st?.clients) == 0, st);

/* 1. server ─────────────────────────────────────────────────────────── */

let r = vpn(A, 'setServer', { enabled: true });

check('setServer staged', r?.state == 'staged', r);

const staged = conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A })?.values ?? {};
const server_priv = staged.wg0?.private_key;

check('staged wg0: wireguard, port 51820, 10.8.0.1/24, a key',
	staged.wg0?.proto == 'wireguard' && staged.wg0?.listen_port == '51820' && staged.wg0?.addresses?.[0] == '10.8.0.1/24' &&
	length(server_priv ?? '') == 44, staged.wg0);

const diff = apply(A, 'diff')?.changes ?? [];

check('diff hides the private key', !has(diff, server_priv) && length(filter(diff, (c) => c.option == 'private_key' && c.value == '(hidden)')) == 1, diff);
check('diff labelled VPN server', length(diff) > 0 && length(filter(diff, (c) => c.label != 'VPN server')) == 0);

st = vpn(A, 'status');

const server_pub = st?.server?.public_key;

check('status: server, public key = wg pubkey of the staged key, never the private one',
	st?.server?.subnet == '10.8.0.0/24' && server_pub == trim(sh(`echo '${server_priv}' | wg pubkey`)) && !has(st, server_priv), st?.server);

/* 2. peers ──────────────────────────────────────────────────────────── */

const p1 = vpn(A, 'addPeer', { name: 'QEMU phone' });
const p2 = vpn(A, 'addPeer', { name: 'QEMU laptop', access: 'lan' });

check('addPeer: 10.8.0.2 full tunnel', p1?.peer?.address == '10.8.0.2' && conf_value(p1?.config, 'AllowedIPs') == '0.0.0.0/0, ::/0', p1);
check('addPeer: 10.8.0.3 home only', p2?.peer?.address == '10.8.0.3' && conf_value(p2?.config, 'AllowedIPs') == '10.8.0.0/24, 192.168.1.0/24', p2);
check('peer config: server key and endpoint', conf_value(p1?.config, 'PublicKey') == server_pub && match(conf_value(p1?.config, 'Endpoint') ?? '', /:51820$/), p1?.config);

const peer_priv = conf_value(p1?.config, 'PrivateKey');

check('peer private key is not kept on the router', length(peer_priv ?? '') == 44 &&
	!has(conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A }), peer_priv));
check('peer public key matches its private key', p1?.peer?.public_key == trim(sh(`echo '${peer_priv}' | wg pubkey`)));

// renewPeer (#52): a new key pair for the laptop, its config once more; the old public key is replaced.
const p2r = vpn(A, 'renewPeer', { id: p2?.peer?.id });
const p2_priv = conf_value(p2r?.config, 'PrivateKey');
const staged_p2 = conn.call('uci', 'get', { config: 'network', section: p2?.peer?.id, ubus_rpc_session: A })?.values;

check('renewPeer: same address and access, new key', p2r?.peer?.address == '10.8.0.3' && p2r?.peer?.access == 'lan' &&
	p2r?.peer?.public_key != p2?.peer?.public_key && p2r?.peer?.public_key == trim(sh(`echo '${p2_priv}' | wg pubkey`)), p2r);
check('renewPeer: staged public key replaced, private key not kept', staged_p2?.public_key == p2r?.peer?.public_key &&
	!has(conn.call('uci', 'get', { config: 'network', ubus_rpc_session: A }), p2_priv), staged_p2);

/* 3. client: a loopback tunnel to our own server ────────────────────── */

const client_conf = join('\n', [
	'[Interface]', `PrivateKey = ${peer_priv}`, 'Address = 10.8.0.2/32', 'DNS = 10.8.0.1', '',
	'[Peer]', `PublicKey = ${server_pub}`, 'AllowedIPs = 0.0.0.0/0', 'Endpoint = 127.0.0.1:51820', 'PersistentKeepalive = 5', '',
]);

r = vpn(A, 'importClient', { name: 'Loopback VPN', config: client_conf });
check('importClient staged as orbo_vpnc1', r?.client?.id == 'orbo_vpnc1' && r?.status?.state == 'staged', r);
check('importClient does not echo the private key', !has(r, peer_priv));

const MAC = '52:54:00:12:34:99', IP = '192.168.1.150';

r = vpn(A, 'updateClient', { id: 'orbo_vpnc1', enabled: true, devices: [{ mac: MAC, ip: IP, kill_switch: true }] });
check('updateClient staged', r?.state == 'staged', r);

/* 4. apply → keep ───────────────────────────────────────────────────── */

r = apply(A, 'apply', { timeout: 60 });
check('apply', r?.state == 'confirming', r);
sleep(3000);
r = apply(A, 'keep');
check('keep', r?.state == 'idle' && r?.last?.outcome == 'kept', r);

const up = (i) => conn.call(`network.interface.${i}`, 'status')?.up;

if (!wait_until('wg0 up', () => up('wg0'), 30) | !wait_until('orbo_vpnc1 up', () => up('orbo_vpnc1'), 30))
	printf('diagnostics:\n%J\n%J\n%s\n', conn.call('network.interface.wg0', 'status'), conn.call('network.interface.orbo_vpnc1', 'status'),
		sh("lsmod | grep -i wireguard; logread | grep -i -E 'wireguard|wg0|vpnc|netifd' | tail -n 30"));

check('wg0 listens on 51820', trim(sh('wg show wg0 listen-port')) == '51820', sh('wg show wg0'));
check('wg0 has both peers', length(filter(split(trim(sh('wg show wg0 peers')), '\n'), length)) == 2, sh('wg show wg0'));
check('wg0 has the renewed key, not the old one', index(sh('wg show wg0 peers'), p2r?.peer?.public_key ?? '-') >= 0 &&
	index(sh('wg show wg0 peers'), p2?.peer?.public_key ?? '-') < 0, sh('wg show wg0 peers'));
check('wg0 address 10.8.0.1/24', index(sh('ip -4 addr show dev wg0'), 'inet 10.8.0.1/24') >= 0, sh('ip -4 addr show dev wg0'));

wait_until('ip rules for the device', () => {
	const rules = sh('ip -4 rule show');

	return index(rules, `from ${IP} lookup main suppress_prefixlength 0`) >= 0 && index(rules, `from ${IP} lookup 1001`) >= 0;
}, 20) || printf('%s\n', sh('ip -4 rule show'));
check('table 1001: default route into the tunnel', index(sh('ip -4 route show table 1001'), 'default dev orbo_vpnc1') >= 0,
	sh('ip -4 route show table 1001'));
check('main table untouched: no default route via the tunnel', index(sh('ip -4 route show table main'), 'default dev orbo_vpnc1') < 0,
	sh('ip -4 route show'));

wait_until('fw4: kill switch rejects the device to wan', () => {
	const nft = sh('nft list ruleset');

	return match(nft, regexp(`ether saddr ${MAC}[^\n]*(reject|jump handle_reject)`)) != null;
}, 20) || printf('%s\n', sh('nft list ruleset | grep -n -i -B2 -A2 52:54:00:12:34:99'));
// fw4 adds wg0 to the vpn zone when netifd reports the device (iface hotplug → fw4 reload), which can
// land a few seconds after the interface is up: wait for it, and show what fw4 rendered if it never does.
if (!wait_until('fw4: wg0 in its zone', () => index(sh('nft list ruleset'), '"wg0"') >= 0, 30))
	printf('%s\n', sh("nft list ruleset | grep -n -i -E 'wg0|vpn' ; uci -q show firewall | grep -i vpn ; ubus call network.interface.wg0 status | grep -E 'up|device'"));
if (!wait_until('fw4: UDP 51820 open on wan', () => index(sh('nft list ruleset'), 'udp dport 51820') >= 0, 10))
	printf('%s\n', sh("nft list ruleset | grep -n -E '51820|Orbo'"));

// Loopback handshake: informational only (it needs the keepalive to fire in time).
let hs = 0;

for (let i = 0; i < 15 && !hs; i++, sleep(1000))
	hs = +(split(trim(sh('wg show orbo_vpnc1 latest-handshakes')), '\t')[1] ?? 0);

printf('note loopback handshake: %s\n', hs ? 'yes' : 'not within 15 s');

st = vpn(A, 'status');
check('status: server up, client up', st?.server?.up === true && st?.clients?.[0]?.up === true && st?.clients?.[0]?.devices?.[0]?.ip == IP, st);
check('status: still no private key', !has(st, server_priv) && !has(st, peer_priv));
printf('status after apply: %J\n', st);

/* 4b. kill switch (#53): a real LAN device loses internet when the tunnel drops ─ */

// A "device" on br-lan: a network namespace behind a veth pair, with the MAC and address the client
// routes. A second identity (another MAC and address, not on the VPN) is the control: the same
// request has to work for it, so a failure is the kill switch and not the VM's network.
const wan_st = conn.call('network.interface.wan', 'status') ?? {};
const DNS = wan_st['dns-server']?.[0] ?? '10.0.2.3';
const NS = 'orboks';
const TIMEOUT = trim(sh('command -v timeout')) ? 'timeout 5 ' : '';
const CTRL_MAC = '52:54:00:12:34:98', CTRL_IP = '192.168.1.151';

if (index(sh('ip netns help'), 'add') < 0 || index(sh('ip link help'), 'veth') < 0 || !length(sh('modinfo veth 2>/dev/null')))
	printf('note installing ip-full and kmod-veth for the kill-switch test: %s\n', trim(sh('apk add ip-full kmod-veth 2>&1 | tail -n 2')));

sh(`ip netns del ${NS}; ip link del ${NS}0`);
const made = sh(join(' && ', [
	`ip netns add ${NS}`,
	`ip link add ${NS}0 type veth peer name ${NS}1`,
	`ip link set ${NS}1 netns ${NS}`,
	`ip link set ${NS}0 master br-lan up`,
	`ip netns exec ${NS} ip link set lo up`,
	'echo made',
]));

check('kill switch: test device on br-lan (netns + veth)', index(made, 'made') >= 0, made);

/** Put the test device on the LAN as mac/ip, then ask the WAN DNS server for a name (forwarded to wan). */
function reaches_internet(mac, ip) {
	sh(join('; ', [
		`ip netns exec ${NS} ip link set ${NS}1 down`,
		`ip netns exec ${NS} ip addr flush dev ${NS}1`,
		`ip netns exec ${NS} ip link set ${NS}1 address ${mac}`,
		`ip netns exec ${NS} ip addr add ${ip}/24 dev ${NS}1`,
		`ip netns exec ${NS} ip link set ${NS}1 up`,
		`ip netns exec ${NS} ip route replace default via 192.168.1.1`,
	]));
	sleep(1500);

	for (let i = 0; i < 3; i++) {
		const out = sh(`ip netns exec ${NS} ${TIMEOUT}nslookup downloads.openwrt.org ${DNS}`);

		if (match(out, /Address[^\n]*[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/) && index(out, 'timed out') < 0)
			return true;

		sleep(1000);
	}

	return false;
}

const tunnel_route = () => index(sh('ip -4 route show table 1001'), 'default dev orbo_vpnc1') >= 0;

// The tunnel drops (netifd takes it down, as when the provider goes away): its route leaves table 1001.
sh('ifdown orbo_vpnc1');
wait_until('tunnel down: table 1001 empty', () => !tunnel_route(), 20);

check('kill switch control: a device not on the VPN reaches the internet', reaches_internet(CTRL_MAC, CTRL_IP),
	sh(`ip netns exec ${NS} ip addr; ip netns exec ${NS} ip route`));
check('kill switch: the VPN device has no internet while the tunnel is down', !reaches_internet(MAC, IP),
	sh(`ip -4 rule show; ip -4 route get ${DNS} from ${IP} iif br-lan; nft list ruleset | grep -i -A2 ${MAC}`));

// Without its tunnel the lookup falls through to the main table: only fw4's reject stands between the
// device and wan. Show that path so a regression is easy to read.
printf('note route of the VPN device with the tunnel down: %s\n', trim(sh(`ip -4 route get ${DNS} from ${IP} iif br-lan`)));

sh('ifup orbo_vpnc1');
wait_until('tunnel back: table 1001 has its route', tunnel_route, 30);
sh(`ip netns del ${NS}; ip link del ${NS}0`);

/* 5. clean up ───────────────────────────────────────────────────────── */

vpn(A, 'removeClient', { id: 'orbo_vpnc1' });
vpn(A, 'removePeer', { id: p1?.peer?.id });
vpn(A, 'removePeer', { id: p2?.peer?.id });

const left = [];

for (let s in ['wg0'])
	push(left, { op: 'delete', config: 'network', section: s });

for (let s in ['orbo_vpn', 'orbo_vpn_lan', 'orbo_vpn_wan', 'orbo_vpn_in'])
	push(left, { op: 'delete', config: 'firewall', section: s });

r = apply(A, 'stage', { ops: left, label: 'test cleanup' });
check('cleanup staged', r?.state == 'staged', r);
apply(A, 'apply', { timeout: 60 });
sleep(3000);
check('cleanup kept', apply(A, 'keep')?.last?.outcome == 'kept');

check('network sections back to stock', sprintf('%J', sort(keys(conn.call('uci', 'get', { config: 'network' })?.values ?? {}))) == sprintf('%J', sections_before));
check('firewall sections back to stock', sprintf('%J', sort(keys(conn.call('uci', 'get', { config: 'firewall' })?.values ?? {}))) == sprintf('%J', fw_before));
wait_until('ip rules gone', () => index(sh('ip -4 rule show'), IP) < 0, 20);

printf('%s\n', sh(DNSMASQ_LOG));
wait_until('dnsmasq still running', () => trim(sh('pidof dnsmasq')) != '', 15);

conn.call('session', 'destroy', { ubus_rpc_session: A });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
