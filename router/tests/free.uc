#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed, `map` and `ds-lite` installed the way the UI does): the Free
// profile (#425) on eth3, whose other end is tests/integration/orange-peer.py on the host. That line has no IPv4 at
// all: a prefix, a description of the tunnel, and a relay that drops what a real one would. This test
//   1. sets eth3 up as `wan2`, then as a Free line with a shared address: address, ports, traffic of the router and
//      of a device on the LAN (a network namespace) both ways, packet sizes, mwan3's pings
//   2. takes the line, the tunnel and the prefix away: the tunnel must come back each time
//   3. full-size packets, and a line that does not carry them
//   4. a full address, then another provider, then plain DHCP: nothing may be left
// It says nothing about a real Free line, which nobody here has tried.
// Needs ORBO_TEST_ORANGE (the peer's HTTP address), ip-full and kmod-veth (run.sh). Restores the configs.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, access, stat, unlink } from 'fs';

const PEER = getenv('ORBO_TEST_ORANGE');
const conn = ubus.connect();
const MAC = '02:11:22:aa:bb:cc', HEX = '021122aabbcc';
const IP = '/usr/libexec/ip-full', NS = 'orbofree', LAN_CLIENT = '192.168.1.77';
// The peer's (orange-peer.py)
const A = { address: '203.0.113.1', ports: [16384, 32767] }, B = { address: '203.0.113.2', ports: [32768, 49151] };
const FULL = '203.0.113.77';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	check(`${what} within ${seconds} s`, false);
}

function peer(path) {
	const p = popen(`uclient-fetch -q -O - ${PEER}${path}`, 'r');
	const out = p.read('all');
	p.close();
	return length(out) ? json(out) : [];
}

const mtu = (dev) => +trim(readfile(`/sys/class/net/${dev}/mtu`) ?? '0');
const ns = (cmd) => system(`${IP} netns exec ${NS} ${cmd} >/dev/null 2>&1`);
const of = (log, kind) => filter(log, (f) => f.kind == kind);
const iface = (id) => conn.call('network.interface', 'status', { interface: id });

const uplink = () => filter(conn.call('orbo.wan', 'status')?.uplinks ?? [], (x) => x.interface == 'wan2')[0];
if (!check('the peer answers', PEER && type(peer('/mode/ok')) == 'array') || !check('eth3 exists', stat('/sys/class/net/eth3') != null))
	exit(1);

const CONFIGS = ['network', 'firewall', 'orbo', 'mwan3'], saved = {};

for (let c in CONFIGS)
	saved[c] = readfile(`/etc/config/${c}`);

// The relay answers the connection samples' pings, which nothing else does in CI: without them an outage would begin
// when this test ends, and the weekly summary (notify.uc) waits for the end of an outage.
const RING = '/tmp/orbo/quality/ring.json', ring = readfile(RING);

const sid = conn.call('session', 'create', { timeout: 900 }).ubus_rpc_session;
const objects = [];

for (let c in ['dhcp', 'firewall', 'network', 'orbo', 'sqm', 'system', 'mwan3', 'wireless'])
	push(objects, [c, 'read'], [c, 'write']);

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.wan', '*']] });

function change(uplink) {
	const s = conn.call('orbo.wan', 'setUplink', { uplink, ubus_rpc_session: sid });

	if (!check('setUplink staged', s != null && !s.error, s ?? conn.error()))
		return false;

	conn.call('orbo.apply', 'apply', { timeout: 120, ubus_rpc_session: sid });

	const st = wait_until('waiting for Keep', () => {
		const x = conn.call('orbo.apply', 'status', { ubus_rpc_session: sid });

		return x?.state == 'confirming' && !length(filter(x.checks ?? [], (c) => c.status == 'pending')) ? x : null;
	}, 60);

	const k = conn.call('orbo.apply', 'keep', { ubus_rpc_session: sid });

	return check('applied and kept', st && k && !k.error, k ?? conn.error());
}

/** The tunnel is up with this address, and the firewall keeps its ports. */
function tunnel_up(what, want) {
	const s = wait_until(`${what}: tunnel with ${want.address}`, () => {
		const x = iface('wan2');

		return x?.up && x['ipv4-address']?.[0]?.address == want.address ? x : null;
	}, 60);

	if (want.ports)
		wait_until(`${what}: ports ${want.ports[0]}-${want.ports[1]} in the firewall`, () => {
			const rules = sh('nft list ruleset');

			return index(rules, `${want.address}:${want.ports[0]}-${want.ports[1]}`) >= 0 && index(rules, 'table inet orbo_free_wan2') >= 0;
		}, 30);

	// The route of the test's traffic went away with the tunnel.
	sh(`ip route replace 198.51.100.0/24 dev ${s?.l3_device}`);
	return s;
}

/** What came through the tunnel, for `dst`. */
const through = (dst) => filter(of(peer('/log'), 'tunnel'), (f) => dst == null || f.inner_dst == dst);

/** Pings, UDP and TCP of the router and of a LAN device; everything must be what the relay lets through. */
function traffic(what) {
	peer('/clear');
	check(`${what}: ping from the router`, system('ping -c 3 -W 2 198.51.100.1 >/dev/null 2>&1') == 0);
	check(`${what}: ping from a LAN device`, ns('ping -c 3 -W 2 198.51.100.2') == 0);
	ns('nslookup -timeout=1 -retry=1 orbo.test 198.51.100.3');
	ns('uclient-fetch -T 2 -q -O /dev/null http://198.51.100.4/');

	const log = through(), bad = filter(log, (f) => !f.good || !f.inner_ok);

	check(`${what}: every packet has the address, ports and tunnel end of the line (${length(log)})`, length(log) >= 6 && !length(bad), slice(bad, 0, 4));
	check(`${what}: UDP and TCP of a LAN device went out`, length(filter(log, (f) => f.inner_dst == '198.51.100.3' && f.inner_proto == 17)) > 0 &&
		length(filter(log, (f) => f.inner_dst == '198.51.100.4' && f.inner_proto == 6)) > 0, map(log, (f) => [f.inner_dst, f.inner_proto]));
	return filter(log, (f) => f.mss)[0]?.mss;
}

/** A ping of `size` bytes in all (IPv4 header included) goes through in one piece, both ways. */
function whole(what, size) {
	peer('/clear');
	check(`${what}: ${size} bytes both ways`, ns(`ping -c 2 -W 2 -s ${size - 28} 198.51.100.5`) == 0);

	const log = through('198.51.100.5');

	check(`${what}: in one piece`, length(log) > 0 && !length(filter(log, (f) => f.fragment || f.inner_len != size)), slice(log, 0, 2));
}

function run_test() {
	/* 1. shared address ───────────────────────────────────────────────── */

	peer('/line/free');
	peer('/prefix/0');
	peer('/map/on');
	peer('/mtu/0');
	sh(`uci set network.wan2=interface; uci set network.wan2.proto=dhcp; uci set network.wan2.device=eth3; uci set network.wan2.metric=20;
		uci commit network`);

	const c0 = cursor();

	c0.foreach('firewall', 'zone', (z) => {
		if (z.name == 'wan')
			sh(`uci add_list firewall.${z['.name']}.network=wan2; uci commit firewall`);
	});
	// A device on the LAN, and a port open to it.
	sh(`uci set firewall.orbo_test=redirect; uci set firewall.orbo_test.src=wan; uci set firewall.orbo_test.dest=lan; uci set firewall.orbo_test.proto=udp;
		uci set firewall.orbo_test.src_dport=20000; uci set firewall.orbo_test.dest_ip=${LAN_CLIENT}; uci set firewall.orbo_test.dest_port=5000; uci commit firewall`);
	sh('ubus call network reload; /etc/init.d/firewall reload');
	print(sh(`${IP} netns add ${NS}; ${IP} link add orbofr0 type veth peer name orbofr1; ${IP} link set orbofr1 netns ${NS}; ${IP} link set orbofr0 master br-lan up;
		${IP} netns exec ${NS} ${IP} link set lo up; ${IP} netns exec ${NS} ${IP} addr add ${LAN_CLIENT}/24 dev orbofr1; ${IP} netns exec ${NS} ${IP} link set orbofr1 up;
		${IP} netns exec ${NS} ${IP} route add default via 192.168.1.1;
		${IP} netns exec ${NS} nft 'table inet orbo_test { chain in { type filter hook input priority 0; udp dport 5000 counter; }; }'; ip rule add pref 1 to 198.51.100.0/24 lookup main`));

	const before = cursor();
	const plain = { network: before.get_all('network'), firewall: before.get_all('firewall') };
	const uplink_free = (o) => ({ interface: 'wan2', proto: 'dhcp', free: { macaddr: MAC, ...(o ?? {}) } });

	/* without the package: refused before anything changes */
	sh('mv /lib/netifd/proto/map.sh /tmp/orbo-map.sh');

	// The command line shows the answer of a failed call too.
	const refused = sh(`ubus call orbo.wan setUplink '${sprintf('%J', { uplink: uplink_free(), ubus_rpc_session: sid })}'`);

	sh('mv /tmp/orbo-map.sh /lib/netifd/proto/map.sh');
	check('refused without the package', index(refused, 'free.package') >= 0 && index(refused, 'not-installed') >= 0, refused);

	peer('/clear');

	if (!change(uplink_free()))
		return;

	const s = tunnel_up('shared', A);
	const six = iface('wan26');

	check('prefix /60 on VLAN 836, with the MAC address of the Freebox', six?.['ipv6-prefix']?.[0]?.address == '2001:db8:dd00:50::' && six['ipv6-prefix'][0].mask == 60 &&
		six.l3_device == 'eth3.836' && trim(readfile('/sys/class/net/eth3.836/address') ?? '') == MAC, six);
	check('the tunnel is OpenWrt\'s, under the uplink\'s name', s?.proto == 'map' && s?.dynamic && s?.l3_device == 'map-wan2', s);

	check('the firewall knows the line\'s device before any interface is up', index(sh('nft list chain inet fw4 input'), '"eth3.836"') > 0);

	const log = peer('/log'), ask = filter(of(log, 'dhcp6'), (f) => f.type == 1)[0]?.options ?? {};

	check('DUID 00030001 + MAC, a prefix asked for', ask['1'] == `00030001${HEX}` && ask['25'] != null, ask);
	check('no DHCPv4 on the line', !length(filter(of(log, 'dhcp4'), (f) => f.vlan == 836)));
	check('OpenWrt\'s own tunnel is not made', iface('wan26_4') == null);
	wait_until('orbo.wan status', () => uplink()?.tunnel?.state == 'up' && uplink().tunnel.mtu, 20);

	const u = uplink();

	check('orbo.wan status', u?.up && u.provider == 'free' && u.ipv4?.address == A.address && sprintf('%J', u.tunnel.ports) == sprintf('%J', [A.ports]) &&
		u.tunnel.shared === true && u.tunnel.mtu == 1460, u);

	const mss = traffic('shared');

	check('TCP segments fit in the tunnel', mss && mss <= 1420, mss);
	whole('shared', 1460);

	/* from the Internet, after the router forgot it ever spoke to the relay */
	const reached = (port) => {
		sh('echo f >/proc/net/nf_conntrack');
		const got = () => +(match(sh(`${IP} netns exec ${NS} nft list table inet orbo_test`), /packets ([0-9]+)/)?.[1] ?? -1), had = got();

		peer('/clear');
		peer(`/push/${port}`);
		sleep(1500);

		// Nothing listens there: the LAN device says so, about the public address and port. The router's firewall answers
		// the same way for a closed port: only the device's own count tells them apart.
		return got() == had + 1 && length(filter(through('198.51.100.9'), (f) => f.icmp == 3 && f.good && f.port == port)) > 0;
	};

	check('a forwarded port of the range reaches the LAN device', reached(20000), through('198.51.100.9'));
	check('a port that is not forwarded does not (control)', !reached(20001));

	/* mwan3: its pings keep an uplink online */
	const mwan_ran = system('/etc/init.d/mwan3 running >/dev/null 2>&1') == 0;

	sh(`uci set mwan3.wan2=interface; uci set mwan3.wan2.enabled=1; uci set mwan3.wan2.family=ipv4; uci set mwan3.wan2.initial_state=offline;
		uci set mwan3.wan2.track_method=ping; uci -q delete mwan3.wan2.track_ip; uci add_list mwan3.wan2.track_ip=198.51.100.6; uci set mwan3.wan2.reliability=1; uci set mwan3.wan2.count=1;
		uci set mwan3.wan2.timeout=2; uci set mwan3.wan2.interval=2; uci set mwan3.wan2.down=3; uci set mwan3.wan2.up=3; uci commit mwan3;
		/etc/init.d/mwan3 restart`);
	peer('/clear');
	wait_until('mwan3 puts the tunnel online', () => trim(readfile('/var/run/mwan3track/wan2/STATUS') ?? '') == 'online', 60);
	sleep(10000);

	const pings = through('198.51.100.6');

	check('mwan3: every ping has an identifier of the port range', length(pings) >= 4 && !length(filter(pings, (f) => !f.good)), slice(pings, 0, 4));
	check('mwan3: still online', trim(readfile('/var/run/mwan3track/wan2/STATUS') ?? '') == 'online');

	/* 2. it comes back ────────────────────────────────────────────────── */

	sh('ubus call network.interface.wan26 down');
	wait_until('no line, no tunnel', () => !iface('wan2')?.up, 20);
	sh('ubus call network.interface.wan26 up');
	tunnel_up('after the line reconnected', A);
	traffic('after the line reconnected');
	wait_until('mwan3 online again', () => trim(readfile('/var/run/mwan3track/wan2/STATUS') ?? '') == 'online', 60);
	writefile('/etc/config/mwan3', saved.mwan3);
	sh(mwan_ran ? '/etc/init.d/mwan3 restart' : '/etc/init.d/mwan3 stop');

	sh('ubus call network.interface.wan2 down');
	sleep(3000);
	tunnel_up('after the tunnel went down', A);

	const uptime = iface('wan2')?.uptime;

	sh('ubus call network reload');
	sleep(3000);
	check('a reload of the network leaves it alone', iface('wan2')?.up && iface('wan2').uptime >= uptime + 2, [uptime, iface('wan2')?.uptime]);

	peer('/prefix/1');
	sh('ubus call network.interface.wan26 renew');
	// Once the old prefix is gone, a minute later: mapcalc takes it as long as it is listed.
	wait_until('new prefix: its tunnel', () => iface('wan2')?.['ipv4-address']?.[0]?.address == B.address, 120);
	tunnel_up('new prefix', B);
	traffic('new prefix');
	check('new prefix: the old ports are gone', index(sh('nft list ruleset'), `${A.address}:`) < 0);
	check('orbo.wan status follows', sprintf('%J', uplink()?.tunnel?.ports) == sprintf('%J', [B.ports]), uplink());

	/* the line stops describing it */
	peer('/map/off');
	sh('ubus call network.interface.wan26 down; sleep 1; ubus call network.interface.wan26 up');
	wait_until('status: the line does not describe the shared address', () => uplink()?.tunnel?.state == 'no-rule', 60);
	peer('/map/on');
	peer('/prefix/0');
	sh('ubus call network.interface.wan26 down; sleep 1; ubus call network.interface.wan26 up');
	tunnel_up('the line describes it again', A);

	/* 3. full-size packets ────────────────────────────────────────────── */

	if (!change(uplink_free({ large: true })))
		return;

	wait_until('1500 bytes in the tunnel', () => mtu('map-wan2') == 1500, 60);
	tunnel_up('full-size', A);
	check('room for them on the line', mtu('eth3') == 1540 && mtu('eth3.836') == 1540, [mtu('eth3'), mtu('eth3.836')]);
	traffic('full-size');
	whole('full-size', 1500);

	peer('/mtu/1500');
	sh('ubus call network.interface.wan26 down; sleep 1; ubus call network.interface.wan26 up');
	wait_until('a line that announces 1500 bytes: 1460 in the tunnel', () => mtu('map-wan2') == 1460, 60);
	tunnel_up('smaller line', A);
	traffic('smaller line');
	whole('smaller line', 1460);
	peer('/mtu/0');

	/* 4. a full address, another provider, plain DHCP ─────────────────── */

	if (!change(uplink_free({ address: FULL })))
		return;

	const f = tunnel_up('full', { address: FULL });

	check('full: a plain tunnel', f?.proto == 'ipip6' && f?.l3_device == 'ipip6-wan2', f);
	check('full: Free\'s end of the prefix', index(sh('ip -6 addr show dev eth3.836'), '2001:db8:dd00:50:0:ffff:ffff:0') >= 0, sh('ip -6 addr show dev eth3.836'));
	check('full: nothing of the shared one', index(sh('nft list tables'), 'orbo_free') < 0 && index(sh('nft list ruleset'), `${A.address}:`) < 0);
	check('full: the packet size of the port is as before', mtu('eth3') == 1500, mtu('eth3'));
	wait_until('full: masquerading', () => ns('ping -c 1 -W 1 198.51.100.7') == 0, 20);
	traffic('full');
	whole('full', 1460);
	check('full: status', uplink()?.tunnel?.shared === false && uplink().tunnel.ports == null && uplink().ipv4?.address == FULL, uplink());

	peer('/prefix/1');
	peer('/clear');
	sh('ubus call network.interface.wan26 renew');
	wait_until('full, new prefix: the end of the tunnel follows', () => index(sh('ip -6 addr show dev eth3.836'), '2001:db8:dd00:a0:0:ffff:ffff:0') >= 0, 60);
	tunnel_up('full, new prefix', { address: FULL });
	wait_until('full, new prefix: traffic', () => ns('ping -c 1 -W 1 198.51.100.7') == 0, 20);
	traffic('full, new prefix');

	/* to a provider with DHCPv4 */
	peer('/line/bouygues');

	if (!change({ interface: 'wan2', proto: 'dhcp', bouygues: { macaddr: MAC } }))
		return;

	const by = wait_until('another provider: its own address', () => iface('wan2')?.['ipv4-address']?.[0]?.address == '89.0.0.77' ? iface('wan2') : null, 60);

	check('another provider: no tunnel left', by?.proto == 'dhcp' && !by.dynamic && by.l3_device == 'eth3.100' && iface('wan2_') == null &&
		!stat('/sys/class/net/ipip6-wan2') && !stat('/sys/class/net/map-wan2'), by);

	/* and straight back, then off */
	peer('/line/free');
	peer('/prefix/0');

	if (!change(uplink_free({ large: true })))
		return;

	tunnel_up('back to Free', A);

	if (!change({ interface: 'wan2', proto: 'dhcp' }))
		return;

	wait_until('off: orbo-free is done', () => !access('/var/run/orbo/free-wan2.json'), 60);
	check('off: no tunnel, no rule, no address', iface('wan2_') == null && iface('wan26_') == null && !stat('/sys/class/net/map-wan2') && index(sh('nft list tables'), 'orbo_free') < 0);
	check('off: the port is as before', mtu('eth3') == 1500 && !stat('/sys/class/net/eth3.836'), mtu('eth3'));

	const c1 = cursor(), now = { network: c1.get_all('network'), firewall: c1.get_all('firewall') };
	const text = (x) => sprintf('%J', map(sort(filter(keys(x ?? {}), (k) => k != '.index')), (k) => [k, x[k]]));

	for (let conf in ['network', 'firewall'])
		for (let name in keys({ ...now[conf], ...plain[conf] }))
			if (text(now[conf][name]) != text(plain[conf][name]))
				check(`${conf}.${name} is as before`, false, { before: plain[conf][name], now: now[conf][name] });

	check('netifd never crashed', index(sh('dmesg'), 'netifd[') < 0, sh('dmesg | grep -F netifd['));
	check('orbo.provider_wan2 is gone', c1.get('orbo', 'provider_wan2') == null);
}

try {
	run_test();
}
catch (e) {
	check(`no exception: ${e.message}\n${e.stacktrace?.[0]?.context}`, false);
}

if (failures)
	printf('note %s\n%s\n%s\n', sh('logread | tail -n 80'), sh('ip -d link show; ip addr; ip route; nft list tables; ifstatus wan2; ifstatus wan26; cat /var/run/orbo/free-wan2.json /tmp/map-wan2.rules'),
		substr(sprintf('%J', slice(peer('/log'), -30)), 0, 6000));

peer('/mode/ok');
peer('/prefix/0');
peer('/map/on');
peer('/mtu/0');
peer('/line/orange');
sh(`ip rule del pref 1; ip route del 198.51.100.0/24; ${IP} link del orbofr0; ${IP} netns del ${NS}`);

for (let c in CONFIGS)
	writefile(`/etc/config/${c}`, saved[c]);

sh('ubus call network reload; /etc/init.d/firewall reload; flock -x /var/run/orbo/free.lock /usr/libexec/orbo-free sync');
sleep(3000);

// Not while a run is about to write (a few seconds each minute).
for (let i = 0; i < 20 && stat('/tmp/orbo/quality/lock'); i++)
	sleep(1000);

if (ring)
	writefile(RING, ring);
else
	unlink(RING);

printf(failures ? '%d checks failed\n' : 'all checks passed\n', failures);
exit(failures ? 1 : 0);
