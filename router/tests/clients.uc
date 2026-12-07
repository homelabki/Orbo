#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/clients.uc`, exit 0 = pass.
//
// orbo.clients end to end against the real rpcd, luci-rpc, netifd, dnsmasq and firewall4:
//   1. list/get: the QEMU host (the SSH peer, 192.168.1.2 on the LAN) is an online client
//   2. rename: kept in /etc/orbo/clients.json, shown in the list, cleared again
//   3. setFixedIp, setLimits, block for a test MAC, each staged through orbo.apply, applied and
//      kept: the dhcp host exists, nft has the limit and the reject rule; then undone the same way
//   4. wake: the magic packet arrives on a local UDP socket bound to port 9
// No Wi-Fi in the VM, and nlbwmon is not installed: the inventory must work without both.

import * as ubus from 'ubus';
import * as socket from 'socket';
import { cursor } from 'uci';
import { popen, readfile, access } from 'fs';

const conn = ubus.connect();
const TM = '02:00:00:0E:57:01', TM12 = '0200000e5701', TM_IP = '192.168.1.240';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function session() {
	const s = conn.call('session', 'create', { timeout: 300 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.clients', '*']] });
	return sid;
}

function api(sid, method, args) {
	return conn.call('orbo.clients', method, { ...(args ?? {}), ubus_rpc_session: sid });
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

/** Applies what is staged with rollback, then keeps it. */
function apply_keep(sid, what) {
	let s = conn.call('orbo.apply', 'apply', { timeout: 30, ubus_rpc_session: sid });

	check(`${what}: applying`, s?.state == 'confirming', s ?? conn.error());
	s = conn.call('orbo.apply', 'keep', { ubus_rpc_session: sid });
	check(`${what}: kept`, s?.state == 'idle' && s?.last?.outcome == 'kept', s ?? conn.error());
}

function find(list, mac) {
	return filter(list ?? [], (c) => c.mac == mac)[0];
}

function forward_chain() {
	return sh('nft list chain inet fw4 forward 2>&1');
}

function ruleset() {
	return sh('nft list ruleset 2>&1');
}

const A = session();

/* 1. list and get ────────────────────────────────────────────────────── */

const peer = split(getenv('SSH_CLIENT') ?? '', ' ')[0];
let r = api(A, 'list');

check('list answers', type(r?.clients) == 'array', r ?? conn.error());

const host = filter(r?.clients ?? [], (c) => c.ipv4 == peer)[0];

check(`the SSH peer ${peer} is a client`, host != null, r?.clients);
check('it is online', host?.online === true, host);
check('QEMU user networking uses a locally administered MAC', host?.random_mac === true, host);
check('it is on the lan network', host?.network == 'lan', host);
check('wired or unknown link (no Wi-Fi in the VM)', host?.connection?.type in ['wired', 'unknown'], host?.connection);
check('the router itself is not listed', !length(filter(r?.clients ?? [], (c) => c.ipv4 == '192.168.1.1')));

const g = host ? api(A, 'get', { mac: lc(host.mac) }) : null;

check('get by MAC (any case)', g?.mac == host?.mac && type(g?.sections) == 'object', g ?? conn.error());
check('get: unknown MAC is not found', api(A, 'get', { mac: '02:00:00:00:00:99' }) == null);
check('get: a bad MAC is refused', api(A, 'get', { mac: 'nope' }) == null);

/* 2. rename ──────────────────────────────────────────────────────────── */

if (host) {
	r = api(A, 'rename', { mac: host.mac, name: 'QEMU host' });
	check('rename', r?.name == 'QEMU host' && r?.custom_name == 'QEMU host', r ?? conn.error());
	check('rename is in /etc/orbo/clients.json', json(readfile('/etc/orbo/clients.json') ?? '{}')[host.mac]?.name == 'QEMU host');
	check('list shows the name', find(api(A, 'list')?.clients, host.mac)?.name == 'QEMU host');
	r = api(A, 'rename', { mac: host.mac, name: '' });
	check('rename cleared', r?.custom_name == null, r);

	// access points (#346): the user's mark, kept in clients.json; umdns answers browse (no other Orbo here).
	check('umdns browse answers', type(conn.call('umdns', 'browse', { array: true })) == 'object', conn.error());
	check('not an access point by default', r?.ap == null, r);
	r = api(A, 'setAccessPoint', { mac: host.mac, ap: true });
	check('marked as an access point', r?.ap?.kind == 'user' && r?.ap_mark === true, r ?? conn.error());
	check('the mark is in /etc/orbo/clients.json', json(readfile('/etc/orbo/clients.json') ?? '{}')[host.mac]?.ap === true);
	r = api(A, 'setAccessPoint', { mac: host.mac, ap: false });
	check('unmarked', r?.ap == null && r?.ap_mark === false, r);
	r = api(A, 'setAccessPoint', { mac: host.mac });
	check('automatic again', r?.ap_mark == null, r);
}

/* 3. fixed IP, limits, block through safe apply ─────────────────────── */

r = api(A, 'setFixedIp', { mac: TM, ip: TM_IP });
check('setFixedIp staged through orbo.apply', r?.state == 'staged' && r?.changes > 0, r ?? conn.error());

const diff = conn.call('orbo.apply', 'diff', { ubus_rpc_session: A });

check('the change set carries a label', length(filter(diff?.changes ?? [], (c) => c.label == `Fixed IP ${TM_IP} for ${TM}`)) > 0, diff);
apply_keep(A, 'fixed IP');
check('dhcp host committed', cursor().get('dhcp', `orbo_${TM12}`, 'ip') == TM_IP);

let t = find(api(A, 'list')?.clients, TM);

check('an offline device with a fixed IP is listed', t?.fixed_ip == TM_IP && t?.online === false, t);
check('setFixedIp: an address in use is refused', api(A, 'setFixedIp', { mac: '02:00:00:0E:57:02', ip: TM_IP }) == null);

r = api(A, 'setLimits', { mac: TM, down: 20000, up: 5000 });
check('setLimits staged', r?.state == 'staged', r ?? conn.error());

const nft = `/etc/orbo/limits/${TM12}-c0a801f0-20000-5000.nft`;

check('limit file written', access(nft));
apply_keep(A, 'limits');
check('limit include committed', cursor().get('firewall', `orbo_limit_${TM12}`, 'path') == nft);
check('nft forward chain has the download limit', wait_until('limit rules', () => index(forward_chain(), 'limit rate over 2500 kbytes/second') >= 0, 20), forward_chain());
check('nft forward chain has the upload limit', index(forward_chain(), 'ether saddr 02:00:00:0e:57:01 limit rate over 625 kbytes/second') >= 0);
check('list shows the limits', find(api(A, 'list')?.clients, TM)?.limits?.down == 20000);

r = api(A, 'block', { mac: TM });
check('block staged', r?.state == 'staged', r ?? conn.error());
apply_keep(A, 'block');
check('nft has the reject rule', wait_until('block rule', () => match(ruleset(), /ether saddr 02:00:00:0e:57:01 .*reject/) != null, 20), ruleset());
check('list shows it blocked', find(api(A, 'list')?.clients, TM)?.blocked === true);
check('block twice is refused', api(A, 'block', { mac: TM }) == null);

api(A, 'unblock', { mac: TM });
api(A, 'setLimits', { mac: TM, down: 0, up: 0 });
api(A, 'setFixedIp', { mac: TM, ip: '' });
check('three removals staged at once', conn.call('orbo.apply', 'status', { ubus_rpc_session: A })?.state == 'staged');
apply_keep(A, 'undo');
check('dhcp host removed', cursor().get('dhcp', `orbo_${TM12}`) == null);
check('limit include removed', cursor().get('firewall', `orbo_limit_${TM12}`) == null);
check('block rule removed', cursor().get('firewall', `orbo_block_${TM12}`) == null);
check('nft rules gone', wait_until('rules removed', () => index(ruleset(), '02:00:00:0e:57:01') < 0, 20), ruleset());

/* 4. Wake-on-LAN ─────────────────────────────────────────────────────── */

const rx = socket.create(socket.AF_INET, socket.SOCK_DGRAM);

rx.setopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, true);
rx.setopt(socket.SOL_SOCKET, socket.SO_BROADCAST, true);
check('listener bound to UDP 9', rx.bind('0.0.0.0:9'), socket.error());

r = api(A, 'wake', { mac: TM });
check('wake sent to the LAN broadcast', r?.sent === true && r?.address == '192.168.1.255' && r?.port == 9, r ?? conn.error());

const ev = socket.poll(3000, rx);
const pkt = length(ev) && ev[0][1] ? rx.recv(512) : null;
let want = '';

for (let i = 0; i < 6; i++)
	want += chr(255);

for (let i = 0; i < 16; i++)
	want += chr(0x02, 0, 0, 0x0e, 0x57, 0x01);

check('the magic packet arrived', pkt == want, pkt != null ? length(pkt) : 'nothing received');
rx.close();

conn.call('orbo.apply', 'discard', { ubus_rpc_session: A });
conn.call('session', 'destroy', { ubus_rpc_session: A });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
