#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): the port role `tv` (#425) with Bouygues, whose live channels come
// on the Internet line itself (VLAN 100), with the real netifd, dnsmasq, fw4, mwan3, igmpproxy and ethtool. Same peer
// and namespaces as tv.uc. The provider's line is `wan2` here, and mwan3 does not use it: no dual WAN. Software flow
// offloading is on. Everything goes through safe apply.
//   1. eth3 becomes the Bouygues line, then tvb0 the TV box's port: the line is not interrupted
//   2. the box: DHCP, Internet by the provider's line though all the rest uses the other, nothing of Home
//   3. live channels: received by the box only, and no longer once it leaves
//   4. the wire: IGMPv2 at priority 5, DHCP at 6, the rest at 0; the provider's queries are answered
//   5. a stream of large packets is relayed whole (openwrt#25713)
//   6. the line goes and comes back
//   7. Orange in its place and back, the port keeps its role; then the port back to Home: nothing is left
// It shows that the parts work together. It says nothing about Bouygues' real service nor a real TV box.
// Needs ORBO_TEST_ORANGE (the peer's HTTP address), ip-full and kmod-veth (run.sh). Restores the configs.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, stat, unlink } from 'fs';

const PEER = getenv('ORBO_TEST_ORANGE');
const HERE = sourcepath(0, true);
const conn = ubus.connect();
const MAC = '02:11:22:aa:bb:cc';
const JOINED = '239.100.0.1', OTHER = '239.100.0.2', STREAM = 5500;
const HOME = '192.168.1.78', LINE = 'eth3.100';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %.1500J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(`{ ${cmd}\n} 2>&1`, 'r');
	const out = p.read('all');
	p.close();
	return out ?? '';
}

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v) {
			check(what, true);
			return v;
		}

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

function peer(path) {
	const out = sh(`uclient-fetch -q -O - ${PEER}${path}`);

	return substr(out, 0, 1) == '[' ? json(out) : null;
}

const iface = (id) => conn.call('network.interface', 'status', { interface: id });
const inside = (ns, cmd) => trim(sh(`ip netns exec ${ns} ${cmd}`));
const pings = (ns, ip) => system(`ip netns exec ${ns} ping -c 2 -W 2 ${ip} >/dev/null 2>&1`) == 0;
const connects = (ns, ip, port) => inside(ns, `ucode ${HERE}/mdns/peer.uc connect ${ip} ${port}`);
const watch = (ns, ip, group, seconds) => +inside(ns, `ucode ${HERE}/tvbox/udp.uc join ${ip} ${group} ${STREAM} ${seconds}`);
const proxy = () => trim(sh('pidof igmpproxy'));

/** Packets of a test counter (nftables, on what leaves by a port). */
function counted(name) {
	const m = match(sh(`nft list counter netdev orbo_tv_test ${name}`), /packets ([0-9]+)/);

	return m ? +m[1] : null;
}

/** The configs as text that can be compared: sections by name, without their position. */
function snapshot(configs) {
	const c = cursor(), out = {};

	for (let n in configs)
		for (let name, s in c.get_all(n) ?? {}) {
			const v = { ...s };

			delete v['.index'];
			out[`${n}.${name}`] = sprintf('%J', map(sort(keys(v)), (k) => [k, v[k]]));
		}

	return out;
}

function same_as(before, configs, what) {
	const now = snapshot(configs);

	for (let k in sort(keys({ ...now, ...before })))
		if (now[k] != before[k])
			check(`${what}: ${k}`, false, { before: before[k], now: now[k] });

	check(`${what}: the settings are as before`, sprintf('%J', sort(keys(now))) == sprintf('%J', sort(keys(before))));
}

if (!check('the peer answers', PEER && peer('/mode/ok') != null) || !check('eth3 exists', stat('/sys/class/net/eth3') != null))
	exit(1);

const CONFIGS = ['network', 'firewall', 'dhcp', 'mwan3', 'orbo'], FILES = [...map(CONFIGS, (c) => `/etc/config/${c}`), '/etc/board.json'];
const saved = {};

for (let f in FILES)
	saved[f] = readfile(f);

const mwan3_on = system('/etc/init.d/mwan3 enabled 2>/dev/null') == 0;
const sid = conn.call('session', 'create', { timeout: 1800 }).ubus_rpc_session;
const objects = [];

for (let c in ['dhcp', 'firewall', 'network', 'orbo', 'sqm', 'system', 'mwan3', 'wireless'])
	push(objects, [c, 'read'], [c, 'write']);

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
conn.call('session', 'grant', {
	ubus_rpc_session: sid, scope: 'ubus',
	objects: [['orbo.apply', '*'], ['orbo.wan', '*'], ['orbo.ports', '*'], ['orbo.packages', '*']],
});

const call = (object, method, args) => conn.call(object, method, { ...(args ?? {}), ubus_rpc_session: sid });

function change(what, object, method, args) {
	const s = call(object, method, args);

	if (!check(`${what}: staged`, s?.state == 'staged', s ?? conn.error()))
		return false;

	call('orbo.apply', 'apply', { timeout: 120 });

	const st = wait_until(`${what}: waiting for Keep`, () => {
		const x = call('orbo.apply', 'status');

		return x?.state == 'confirming' && !length(filter(x.checks ?? [], (c) => c.status == 'pending')) ? x : null;
	}, 60);
	const k = st ? call('orbo.apply', 'keep') : null;

	return check(`${what}: kept`, k?.state == 'idle', k ?? conn.error());
}

const change_line = (what, profile) => change(what, 'orbo.wan', 'setUplink', { uplink: { interface: 'wan2', proto: 'dhcp', ...profile } });
const BOUYGUES = { bouygues: { macaddr: MAC } }, ORANGE = { orange: { username: 'fti/abc1234', password: 'xyz9876', macaddr: MAC } };
const roles = (role) => ({ eth0: 'lan', tvb0: role, eth1: 'wan', eth3: 'wan2' });
const relay = (dev) => index(readfile('/var/etc/orbo-igmpproxy.conf') ?? '', `phyint ${dev} upstream`) >= 0 && length(proxy()) > 0;
const table = () => trim(sh('ip -4 route show table 903 2>/dev/null'));
const merging = () => trim(sh('ethtool -k eth3 | grep rx-gro-list'));
const line_up = (address) => wait_until(`the line is up: ${address}`, () => iface('wan2')?.['ipv4-address']?.[0]?.address == address, 60);

/** Each of these leaves with this priority, and there is at least one. */
function all_pcp(name, frames, pcp, vlan) {
	const bad = filter(frames, (f) => f.pcp != pcp || f.vlan != vlan);

	check(`${name}: VLAN ${vlan}, priority ${pcp} (${length(frames)} frames)`, length(frames) > 0 && !length(bad), slice(bad, 0, 3));
}

function run_test() {
	/* Two LAN ports, two Internet lines. mwan3 as OpenWrt sets it up: only the first one. */
	sh(`ip netns add orbotvbox; ip link add tvb0 type veth peer name tvb1; ip link set tvb1 netns orbotvbox; ip link set tvb0 up
		ip netns exec orbotvbox ip link set lo up; ip netns exec orbotvbox ip link set tvb1 up`);
	writefile('/etc/board.json', sprintf('%J', {
		model: { id: 'orbo,tv', name: 'Orbo test router' },
		network: { lan: { ports: ['eth0', 'tvb0', 'eth3'], protocol: 'static' }, wan: { device: 'eth1', protocol: 'dhcp' } },
	}));
	writefile('/etc/config/mwan3', join('\n', [
		"config globals 'globals'", "\toption mmx_mask '0x3F00'",
		"config interface 'wan'", "\toption enabled '1'", "\toption family 'ipv4'",
		"config interface 'wan2'", "\toption enabled '0'", "\toption family 'ipv4'",
		"config member 'wan_m1'", "\toption interface 'wan'", "\toption metric '1'", "\toption weight '1'",
		"config policy 'wan_only'", "\tlist use_member 'wan_m1'",
		"config rule 'default_rule_v4'", "\toption dest_ip '0.0.0.0/0'", "\toption family 'ipv4'", "\toption use_policy 'wan_only'", '',
	]));

	const c = cursor();

	c.foreach('network', 'device', (s) => {
		if (s.name == 'br-lan')
			c.set('network', s['.name'], 'ports', ['eth0', 'tvb0']);
	});
	c.set('network', 'wan', 'metric', '10');
	c.set('network', 'wan2', 'interface');
	c.set('network', 'wan2', 'proto', 'dhcp');
	c.set('network', 'wan2', 'device', 'eth3');
	c.set('network', 'wan2', 'metric', '20');
	c.commit('network');
	c.foreach('firewall', 'zone', (z) => {
		if (z.name == 'wan')
			c.set('firewall', z['.name'], 'network', uniq([...(type(z.network) == 'array' ? z.network : split(z.network ?? '', ' ')), 'wan2']));
	});
	c.foreach('firewall', 'defaults', (s) => {
		c.set('firewall', s['.name'], 'flow_offloading', '1');
	});
	c.commit('firewall');
	sh('ubus call network reload; /etc/init.d/firewall reload; /etc/init.d/mwan3 enable; /etc/init.d/mwan3 restart');
	wait_until('the first line is up', () => iface('wan')?.up, 60);

	/* A device on Home. */
	sh(`ip netns add orbotvhome; ip link add tvh0 type veth peer name tvh1; ip link set tvh1 netns orbotvhome; ip link set tvh0 master br-lan up
		ip netns exec orbotvhome ip link set lo up; ip netns exec orbotvhome ip addr add ${HOME}/24 dev tvh1; ip netns exec orbotvhome ip link set tvh1 up
		ip netns exec orbotvhome ip route add default via 192.168.1.1`);

	/* 1. provider, then port ────────────────────────────────────────── */

	peer('/line/bouygues');

	if (!change_line('Bouygues', BOUYGUES))
		return;

	line_up('89.0.0.77');

	const offered = call('orbo.ports', 'getRoles');

	check('a TV port is offered', offered?.tv?.provider == 'bouygues' && offered.tv.uplink == 'wan2', offered);
	check('IGMPv2 is forced on the line', trim(readfile(`/proc/sys/net/ipv4/conf/${LINE}/force_igmp_version`) ?? '') == '2');

	const before = snapshot(CONFIGS), device = readfile(`/sys/class/net/${LINE}/ifindex`), uptime = iface('wan2')?.uptime, at = time();

	peer('/clear');

	if (!change('TV port', 'orbo.ports', 'setRoles', { roles: roles('tv') }))
		return;

	const now = call('orbo.ports', 'getRoles');

	check('the role reads back', now?.roles?.tvb0 == 'tv', now);
	check('saving the same roles changes nothing', call('orbo.ports', 'setRoles', { roles: roles('tv') })?.state == 'idle');
	check('the line was not interrupted', readfile(`/sys/class/net/${LINE}/ifindex`) == device && iface('wan2')?.uptime >= uptime + time() - at - 2,
		[uptime, time() - at, iface('wan2')?.uptime]);
	check('no TV VLAN', !stat('/sys/class/net/eth3.840') && iface('orbo_tv_up') == null);
	wait_until('igmpproxy installed itself and relays from the line', () => relay(LINE), 300);
	wait_until('the install job is over', () => !call('orbo.packages', 'wanted')?.job && index(sh('ps w | grep "[a]pk "'), 'igmpproxy') < 0, 60);
	wait_until('one igmpproxy, from the line', () => relay(LINE) && length(split(proxy(), ' ')) == 1, 20);

	/* 2. the box ────────────────────────────────────────────────────── */

	writefile('/tmp/orbo-tvbox.sh', `#!/bin/sh
[ "$1" = bound ] || exit 0
set > /tmp/orbo-tvbox.env
ip addr add "$ip/$mask" dev "$interface"
ip route add default via "$router"
`);
	sh('chmod +x /tmp/orbo-tvbox.sh');

	const said = inside('orbotvbox', 'udhcpc -i tvb1 -f -n -q -t 10 -T 3 -s /tmp/orbo-tvbox.sh');
	const env = {};

	for (let l in split(readfile('/tmp/orbo-tvbox.env') ?? '', '\n')) {
		const m = match(l, /^([a-z0-9]+)='(.*)'$/);

		if (m)
			env[m[1]] = m[2];
	}

	const ip = env.ip, router = env.router;

	if (!check('the box has an address of its own network', match(ip ?? '', /^192\.168\.50\./) && router == '192.168.50.1', { said, env }))
		return;

	check("the provider's DNS servers, and nothing of Orange", env.dns == '194.158.122.10 194.158.122.15' && env.opt125 == null, env);
	check("a table with the provider's line only", match(table(), /^default via 89\.0\.0\.1 dev eth3\.100 [^\n]*$/), [table(), sh('ip rule')]);
	check('the router itself uses the first line (control)', index(sh('ip -4 route get 198.51.100.9'), 'dev eth1') > 0, sh('ip -4 route get 198.51.100.9'));

	peer('/clear');
	check("the box's Internet works", pings('orbotvbox', '198.51.100.9'));
	sh(`ip netns exec orbotvbox ucode ${HERE}/tvbox/udp.uc send 194.158.122.10 53`);
	pings('orbotvhome', '198.51.100.10');
	sleep(500);

	const log = peer('/log') ?? [], of_box = filter(log, (f) => f.dst == '198.51.100.9');

	all_pcp("the box leaves by the provider's line", of_box, 0, 100);
	check('behind its address', !length(filter(of_box, (f) => f.ip_src != '89.0.0.77')), of_box[0]);
	check('its DNS packets are not answered by the router', length(filter(log, (f) => f.dst == '194.158.122.10' && f.proto == 17)) > 0);
	check('Home keeps to the first line (control)', !length(filter(log, (f) => f.dst == '198.51.100.10')));
	check('the box cannot reach a device on Home', !pings('orbotvbox', HOME));
	check('and what it sends there does not leave by the line', !length(filter(peer('/log') ?? [], (f) => f.dst == HOME)));
	check('nor the router', !pings('orbotvbox', router) && !pings('orbotvbox', '192.168.1.1') && connects('orbotvbox', router, 8888) == 'closed');
	check('a device on Home cannot reach the box', !pings('orbotvhome', ip));

	/* 3. live channels ──────────────────────────────────────────────── */

	writefile('/tmp/orbo-tv-test.nft', `table netdev orbo_tv_test {
	counter home { }
	counter box_joined { }
	counter box_other { }
	chain h { type filter hook egress device "tvh0" priority 0; ip daddr 239.100.0.0/16 counter name "home"; }
	chain b { type filter hook egress device "tvb0" priority 0; ip daddr ${JOINED} counter name "box_joined"; ip daddr ${OTHER} counter name "box_other"; }
}
`);
	check('counters on both ports', system('nft -f /tmp/orbo-tv-test.nft') == 0);
	check('flow offloading is on (control)', index(sh('nft list table inet fw4'), 'flowtable ft') > 0);
	/* DEBUG */
	system(`mkdir -p /tmp/real; cp /usr/sbin/igmpproxy /tmp/real/igmpproxy; rm /usr/sbin/igmpproxy
		printf '#!/bin/sh\nexec /tmp/real/igmpproxy -d -v -v "$@" 2>/tmp/igmp.log\n' >/usr/sbin/igmpproxy; chmod +x /usr/sbin/igmpproxy
		/etc/init.d/orbo-tv restart; sleep 8; pidof igmpproxy
		nft -f - <<'X'
table inet dbg {
	chain pre { type filter hook prerouting priority -400; ip protocol igmp log prefix "PRE "; }
	chain inp { type filter hook input priority 300; ip protocol igmp log prefix "INP "; }
	chain out { type filter hook output priority -400; ip protocol igmp log prefix "OUT "; }
	chain post { type filter hook postrouting priority 400; ip protocol igmp log prefix "POST "; }
}
X`);
	system(`(for i in $(seq 1 60); do echo "== $(cut -d' ' -f1 /proc/uptime)"; cat /proc/net/igmp; ip netns exec orbotvbox cat /proc/net/igmp; bridge mdb show; sleep 1; done) >/tmp/igmp-sample.txt 2>&1 &`);
	peer('/clear');
	peer('/stream/on');
	sleep(3000);
	check('nothing is sent to the box before it asks', counted('box_joined') === 0 && counted('box_other') === 0, sh('nft list table netdev orbo_tv_test'));

	system(`ip netns exec orbotvhome ucode ${HERE}/tvbox/udp.uc join ${HOME} ${JOINED} ${STREAM} 12 >/tmp/orbo-tv-home.txt 2>&1 &`);

	const got = watch('orbotvbox', ip, JOINED, 12);

	check(`the box receives the channel it joined (${got} datagrams)`, got > 10, got);
	check('only that one', counted('box_joined') > 10 && counted('box_other') === 0, sh('nft list table netdev orbo_tv_test'));
	/* IGMP reports go to the group's address too, and are tracked: only UDP counts. */
	const tracked = split(readfile('/proc/net/nf_conntrack') ?? '', '\n');

	check('the streams skip connection tracking', length(tracked) > 1 && !length(filter(tracked, (l) => match(l, /udp .*dst=239\.100\./))),
		filter(tracked, (l) => index(l, 'dst=239.100.') >= 0));
	wait_until('the channel stops once the box has left it', () => {
		const n = counted('box_joined');

		sleep(2000);
		return counted('box_joined') === n;
	}, 15);
	check('the device on Home that joined it receives nothing', trim(readfile('/tmp/orbo-tv-home.txt') ?? '') === '0', readfile('/tmp/orbo-tv-home.txt'));
	check('no TV stream leaves by a Home port', counted('home') === 0, counted('home'));

	sleep(45000);
	print('DEBUG peer ', sprintf('%J', filter(peer('/log') ?? [], (f) => f.kind == 'igmp')), '\n');
	print('DEBUG conntrack ', join('\n', filter(tracked, (l) => index(l, 'dst=239.100.') >= 0)), '\n');
	print(sh('dmesg | grep -E "(PRE|INP|OUT|POST) "; cat /tmp/igmp.log; cat /tmp/igmp-sample.txt; nft list ruleset | grep -n -i igmp'));
	exit(1);

	/* 4. the wire ───────────────────────────────────────────────────── */

	sh('ubus call network.interface.wan2 renew');
	sleep(1500);

	const wire = filter(peer('/log') ?? [], (f) => f.vlan == 100), igmp = filter(wire, (f) => f.kind == 'igmp');

	all_pcp('IGMP', igmp, 5, 100);
	check('only IGMPv2, from the address of the line', length(igmp) > 0 && !length(filter(igmp, (f) => !(f.type in [0x16, 0x17]) || f.ip_src != '89.0.0.77')), igmp);
	check('the channel was asked for, then left', length(filter(igmp, (f) => JOINED in f.groups)) > 0 && length(filter(igmp, (f) => JOINED in f.left)) > 0, igmp);
	check('and not the other one', !length(filter(igmp, (f) => OTHER in f.groups)));
	all_pcp('DHCP', filter(wire, (f) => f.kind in ['dhcp4', 'dhcp6']), 6, 100);
	check('all the rest at 0', !length(filter(wire, (f) => !(f.kind in ['igmp', 'dhcp4', 'dhcp6']) && f.pcp != 0)),
		filter(wire, (f) => !(f.kind in ['igmp', 'dhcp4', 'dhcp6']) && f.pcp != 0)[0]);

	/* the provider asks who still watches */
	system(`ip netns exec orbotvbox ucode ${HERE}/tvbox/udp.uc join ${ip} ${JOINED} ${STREAM} 12 >/tmp/orbo-tv-box.txt 2>&1 &`);
	sleep(4000);
	peer('/clear');
	peer('/query');
	sleep(2500);
	all_pcp("the provider's query is answered", filter(peer('/log') ?? [], (f) => f.kind == 'igmp' && JOINED in (f.groups ?? [])), 5, 100);
	peer('/stream/off');
	sleep(7000);

	/* 5. large packets ──────────────────────────────────────────────── */

	function burst() {
		system(`ip netns exec orbotvbox ucode ${HERE}/tvbox/udp.uc join ${ip} ${JOINED} ${STREAM} 6 >/dev/null 2>&1 &`);
		sleep(2500);

		const n = counted('box_joined');

		peer('/burst');
		sleep(1500);

		const m = counted('box_joined') - n;

		sleep(4000);
		return m;
	}

	check('the line\'s port does not merge packets', merging() == 'rx-gro-list: off', merging());

	const whole = burst();

	check(`200 packets of 1328 bytes back to back: ${whole} reach the box`, whole >= 196, sh('grep ^Ip: /proc/net/snmp'));
	sh('ethtool -K eth3 rx-gro-list on');
	printf('note with packets merged, as OpenWrt does: %d of 200\n', burst());
	sh('ethtool -K eth3 rx-gro-list off');

	/* 6. the line goes and comes back ───────────────────────────────── */

	sh('ifdown wan2');
	wait_until('the line is down: no relay, no route', () => !length(proxy()) && !length(table()), 30);
	sh('ifup wan2');
	line_up('89.0.0.77');
	wait_until('both are back', () => relay(LINE) && index(table(), `dev ${LINE}`) > 0, 30);
	sleep(3000);
	peer('/stream/on');
	check('and the channel too', watch('orbotvbox', ip, JOINED, 12) > 10);
	peer('/stream/off');

	/* 7. from one provider to the other ─────────────────────────────── */

	peer('/line/orange');

	if (!change_line('Orange', ORANGE))
		return;

	line_up('90.0.0.77');
	wait_until("the relay moved to Orange's TV VLAN", () => relay('eth3.840'), 60);
	check('the port kept its role', call('orbo.ports', 'getRoles')?.roles?.tvb0 == 'tv' && call('orbo.ports', 'getRoles')?.tv?.provider == 'orange');
	check('nothing of Bouygues is left', !stat(`/sys/class/net/${LINE}`) && index(sh('uci show dhcp'), '194.158.122') < 0 &&
		sh('uci get firewall.orbo_tvwan_streams.src') == 'orbo_tvwan\n' && index(sh('nft list tables netdev'), 'orbo_bouygues') < 0, sh('uci show | grep orbo_tv'));
	wait_until('the box keeps to the line, still without dual WAN', () => index(table(), 'dev eth3.832') > 0, 20);
	peer('/clear');
	pings('orbotvbox', '198.51.100.9');
	all_pcp('its Internet', filter(peer('/log') ?? [], (f) => f.dst == '198.51.100.9'), 0, 832);
	peer('/stream/on');
	check('it receives a channel', watch('orbotvbox', ip, JOINED, 12) > 10);
	peer('/stream/off');
	peer('/line/bouygues');

	if (!change_line('back to Bouygues', BOUYGUES))
		return;

	line_up('89.0.0.77');
	wait_until('the relay is on the Internet line again', () => relay(LINE), 60);
	check('nothing of Orange is left', !stat('/sys/class/net/eth3.840') && index(sh('uci show'), 'orbo_tv_up') < 0 &&
		!match(sh('nft list table inet fw4'), /(jump|goto) [a-z_]*orbo_tvwan|eth3\.840/) && index(sh('uci show dhcp'), 'orange') < 0, sh('uci show | grep orbo_tv'));
	peer('/stream/on');
	check('the box receives the channel', watch('orbotvbox', ip, JOINED, 12) > 10);
	peer('/stream/off');
	sh('nft delete table netdev orbo_tv_test');

	if (!change('port back to Home', 'orbo.ports', 'setRoles', { roles: roles('lan') }))
		return;

	wait_until('igmpproxy stopped', () => !length(proxy()), 30);
	wait_until('no TV bridge', () => !stat('/sys/class/net/br-orbo-tv'), 30);
	wait_until('no route nor ip rule', () => !length(table()) && index(sh('ip rule'), '192.168.50.') < 0, 20);
	wait_until('packets are merged as before', () => merging() == 'rx-gro-list: on', 20);
	check('no state left', !stat('/var/etc/orbo-igmpproxy.conf') && !stat('/var/run/orbo/tv-line'));
	wait_until('nothing in the firewall', () => !match(sh('nft list table inet fw4'), /(jump|goto) [a-z_]*orbo_tv|br-orbo-tv|224\.0\.0\.0/), 20);
	same_as(before, CONFIGS, 'port back to Home');
	check('the line is still up', iface('wan2')?.up);
}

try {
	run_test();
}
catch (e) {
	check(`no exception: ${e.message}\n${e.stacktrace?.[0]?.context}`, false);
}

if (failures)
	printf('note %s\n', sh(`logread | grep -v dropbear | tail -n 60; ip -d link show; ip rule; ip mroute; cat /var/etc/orbo-igmpproxy.conf; ls -l /etc/rc.d/*igmpproxy* /etc/rc.d/*orbo-tv*
		mwan3 status; uci show network; uci show mwan3; nft list tables; cat /tmp/orbo-tvbox.env; ip -4 route show table 903; ethtool -k eth3 | grep gro; cat /proc/net/ip_mr_cache; for d in /tmp/orbo/packages/jobs/*/; do tail -n 5 $d/log; done`));

peer('/stream/off');
peer('/line/orange');
call('orbo.apply', 'revert');
call('orbo.apply', 'discard');
sh('nft delete table netdev orbo_tv_test; ip netns del orbotvbox; ip netns del orbotvhome; ip link del tvb0; ip link del tvh0; rm -f /tmp/orbo-tvbox.* /tmp/orbo-tv-*');

for (let f in FILES)
	saved[f] == null ? unlink(f) : writefile(f, saved[f]);

sh(`/etc/init.d/mwan3 stop; ${mwan3_on ? '/etc/init.d/mwan3 start' : '/etc/init.d/mwan3 disable'}
	ubus call network reload; /etc/init.d/firewall reload; /etc/init.d/dnsmasq restart; /etc/init.d/orbo-tv restart; /usr/libexec/orbo-orange sync; apk del igmpproxy ethtool`);
sleep(5000);
printf(failures ? '%d checks failed\n' : 'all checks passed\n', failures);
exit(failures ? 1 : 0);
