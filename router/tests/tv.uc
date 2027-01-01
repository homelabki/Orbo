#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): the port role `tv` (#425) with the real netifd, dnsmasq,
// fw4, mwan3 and igmpproxy. eth3 ends at tests/integration/orange-peer.py on the host, which also stands for the
// provider's TV service: on VLAN 840 it sends two multicast streams all the time and writes down what arrives.
// The TV box is a network namespace behind a made-up LAN port, `tvb0`; another one is a device on Home.
//   1. eth3 becomes `wan2` with the Orange profile (made-up login), then tvb0 the TV box's port, each through safe apply
//   2. igmpproxy installs itself; the package's own service is off
//   3. the box: DHCP options byte by byte, its DNS packets leave as they are, Internet by the provider's line while
//      all the rest uses the other (mwan3), nothing of Home nor of the router
//   4. the box joins a channel and receives it; the other one is not sent; Home gets nothing, even when it asks
//   5. what leaves on VLAN 840: IGMP only, priority 5
//   6. the port back to Home: nothing is left. Then a TV port again, and SFR in place of Orange: nothing is left either
// Bouygues' TV service and the change from one to the other: tv-bouygues.uc.
// It shows that the parts work together. It says nothing about Orange's real service nor a real TV box.
// Needs ORBO_TEST_ORANGE (the peer's HTTP address), ip-full and kmod-veth (run.sh). Restores the configs.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, stat, unlink } from 'fs';

const PEER = getenv('ORBO_TEST_ORANGE');
const HERE = sourcepath(0, true);
const conn = ubus.connect();
const MAC = '02:11:22:aa:bb:cc', SERIAL = 'TEST0001';
const JOINED = '239.100.0.1', OTHER = '239.100.0.2', STREAM = 5500;
const HOME = '192.168.1.78';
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

const uplink = (orange) => ({ uplink: { interface: 'wan2', proto: 'dhcp', ...(orange ? { orange } : {}) } });
const ORANGE = { username: 'fti/abc1234', password: 'xyz9876', macaddr: MAC };
const roles = (role) => ({ eth0: 'lan', tvb0: role, eth1: 'wan', eth3: 'wan2' });

function gone(what) {
	wait_until(`${what}: igmpproxy stopped`, () => !length(proxy()), 30);
	wait_until(`${what}: no TV device`, () => !stat('/sys/class/net/eth3.840') && !stat('/sys/class/net/br-orbo-tv'), 30);
	check(`${what}: no igmpproxy configuration`, !stat('/var/etc/orbo-igmpproxy.conf'));
	// fw4 leaves the chains of a zone that went, empty: nothing leads to them.
	wait_until(`${what}: no firewall zone`, () => !match(sh('nft list table inet fw4'), /(jump|goto) [a-z_]*orbo_tv|br-orbo-tv|eth3\.840/), 20);
	check(`${what}: no section`, index(sh('uci show'), 'orbo_tv') < 0 && index(sh('uci show orbo'), 'orbo.tv') < 0, sh('uci show | grep -e orbo_tv -e orbo.tv'));
	wait_until(`${what}: the port is on Home`, () => index(sh('ls /sys/class/net/br-lan/brif'), 'tvb0') >= 0, 20);
}

function run_test() {
	/* The router: two LAN ports, two Internet lines, all traffic on the first (as Orbo's failover does). */
	sh(`ip netns add orbotvbox; ip link add tvb0 type veth peer name tvb1; ip link set tvb1 netns orbotvbox; ip link set tvb0 up
		ip netns exec orbotvbox ip link set lo up; ip netns exec orbotvbox ip link set tvb1 up`);
	writefile('/etc/board.json', sprintf('%J', {
		model: { id: 'orbo,tv', name: 'Orbo test router' },
		network: { lan: { ports: ['eth0', 'tvb0', 'eth3'], protocol: 'static' }, wan: { device: 'eth1', protocol: 'dhcp' } },
	}));
	writefile('/etc/config/mwan3', join('\n', [
		"config globals 'globals'", "\toption mmx_mask '0x3F00'",
		"config interface 'wan'", "\toption enabled '1'", "\toption family 'ipv4'",
		"config interface 'wan2'", "\toption enabled '1'", "\toption family 'ipv4'",
		"config member 'wan_m1'", "\toption interface 'wan'", "\toption metric '1'", "\toption weight '1'",
		"config member 'wan2_m2'", "\toption interface 'wan2'", "\toption metric '2'", "\toption weight '1'",
		"config policy 'failover'", "\tlist use_member 'wan_m1'", "\tlist use_member 'wan2_m2'",
		"config rule 'default_rule_v4'", "\toption dest_ip '0.0.0.0/0'", "\toption family 'ipv4'", "\toption use_policy 'failover'", '',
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
	c.commit('firewall');
	sh('ubus call network reload; /etc/init.d/firewall reload; /etc/init.d/mwan3 enable; /etc/init.d/mwan3 restart');
	wait_until('the first line is up', () => iface('wan')?.up, 60);

	/* A device on Home. */
	sh(`ip netns add orbotvhome; ip link add tvh0 type veth peer name tvh1; ip link set tvh1 netns orbotvhome; ip link set tvh0 master br-lan up
		ip netns exec orbotvhome ip link set lo up; ip netns exec orbotvhome ip addr add ${HOME}/24 dev tvh1; ip netns exec orbotvhome ip link set tvh1 up
		ip netns exec orbotvhome ip route add default via 192.168.1.1`);

	/* 1. provider, then port ────────────────────────────────────────── */

	const bare = call('orbo.ports', 'getRoles');

	check('no TV port is offered without a provider that has TV', bare?.tv == null && bare?.roles?.tvb0 == 'lan', bare);

	// A refusal comes with a ubus error: no body here (the codes are unit-tested).
	const refused = call('orbo.ports', 'setRoles', { roles: roles('tv') });

	check('and none is accepted', (refused == null || refused.error != null) && call('orbo.apply', 'status')?.state == 'idle', refused);

	if (!change('Orange', 'orbo.wan', 'setUplink', uplink(ORANGE)))
		return;

	wait_until('the line is up on VLAN 832', () => iface('wan2')?.['ipv4-address']?.[0]?.address == '90.0.0.77', 60);

	const offered = call('orbo.ports', 'getRoles');

	check('now a TV port is offered', offered?.tv?.provider == 'orange' && offered.tv.uplink == 'wan2', offered);

	const before = snapshot(CONFIGS);

	peer('/clear');

	if (!change('TV port', 'orbo.ports', 'setRoles', { roles: roles('tv'), tv: { serial: SERIAL } }))
		return;

	const now = call('orbo.ports', 'getRoles');

	check('the role reads back', now?.roles?.tvb0 == 'tv' && now?.tv?.serial == SERIAL, now);
	check('saving the same roles changes nothing', call('orbo.ports', 'setRoles', { roles: roles('tv') })?.state == 'idle');
	wait_until('both TV networks are up', () => iface('orbo_tv')?.up && iface('orbo_tv_up')?.up, 30);
	check('the port is on a bridge of its own', trim(sh('ls /sys/class/net/br-orbo-tv/brif')) == 'tvb0' && index(sh('ls /sys/class/net/br-lan/brif'), 'tvb0') < 0);
	check('IGMP snooping is on', trim(readfile('/sys/class/net/br-orbo-tv/bridge/multicast_snooping') ?? '') == '1');

	/* 2. igmpproxy ──────────────────────────────────────────────────── */

	// The package starts its own service first, until the install job hands over to Orbo's.
	wait_until("igmpproxy installed itself and Orbo's service runs it", () => index(sh('ps w | grep "[i]gmpproxy"'), '-n /var/etc/orbo-igmpproxy.conf') > 0, 300);
	wait_until('the install job is over', () => !call('orbo.packages', 'wanted')?.job && index(sh('ps w | grep "[a]pk "'), 'igmpproxy') < 0, 60);
	check('one igmpproxy, with the configuration of Orbo', length(split(proxy(), ' ')) == 1 && index(sh('ps w | grep "[i]gmpproxy"'), '/var/etc/orbo-igmpproxy.conf') > 0, sh('ps w | grep igmpproxy'));
	check("the package's own service is off", system('/etc/init.d/igmpproxy enabled') != 0);

	/* 3. the box ────────────────────────────────────────────────────── */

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

	check("the provider's DNS servers and domain", env.dns == '81.253.149.10 80.10.246.3' && env.domain == 'orange.fr', env);
	check('option 125, sent without being asked for: the Livebox', env.opt125 == '00000de9' + '1d' +
		'0406' + hexenc('021122') + '0508' + hexenc(SERIAL) + '0609' + hexenc('Livebox 4'), env.opt125);

	peer('/clear');
	sh(`ip netns exec orbotvbox ucode ${HERE}/tvbox/udp.uc send 81.253.149.10 53`);
	/* mwan3 has the box's network in the line's table or not, depending on which came up first: the worse case. */
	sh('ip -4 route del 192.168.50.0/24 table 2');
	wait_until("by the provider's line, though all the rest uses the other", () => pings('orbotvbox', '198.51.100.9'), 60);
	sh(`ip netns exec orbotvbox ucode ${HERE}/tvbox/udp.uc send 81.253.149.10 53`);
	pings('orbotvhome', '198.51.100.10');
	sleep(500);

	const log = peer('/log') ?? [];
	const of_box = filter(log, (f) => f.dst == '198.51.100.9'), dns = filter(log, (f) => f.dst == '81.253.149.10' && f.proto == 17);

	check('the box is behind the address of the line, on VLAN 832, priority 0', length(of_box) > 0 &&
		!length(filter(of_box, (f) => f.vlan != 832 || f.pcp != 0 || f.ip_src != '90.0.0.77')), of_box[0]);
	check('its DNS packets are not answered by the router', length(dns) > 0, sh('nft list table inet fw4 | grep -i redirect'));
	check('Home keeps to the first line (control)', !length(filter(log, (f) => f.dst == '198.51.100.10')));

	check('the box cannot reach a device on Home', !pings('orbotvbox', HOME));
	check('nor the router', !pings('orbotvbox', router) && !pings('orbotvbox', '192.168.1.1') &&
		connects('orbotvbox', router, 8888) == 'closed' && connects('orbotvbox', '192.168.1.1', 80) == 'closed');
	check('a device on Home cannot reach the box', !pings('orbotvhome', ip));
	check('Home reaches the router (control)', pings('orbotvhome', '192.168.1.1') && connects('orbotvhome', '192.168.1.1', 8888) == 'open');

	/* 4. live channels ──────────────────────────────────────────────── */

	writefile('/tmp/orbo-tv-test.nft', `table netdev orbo_tv_test {
	counter home { }
	counter box_joined { }
	counter box_other { }
	chain h { type filter hook egress device "tvh0" priority 0; ip daddr 239.100.0.0/16 counter name "home"; }
	chain b { type filter hook egress device "tvb0" priority 0; ip daddr ${JOINED} counter name "box_joined"; ip daddr ${OTHER} counter name "box_other"; }
}
`);
	check('counters on both ports', system('nft -f /tmp/orbo-tv-test.nft') == 0);
	peer('/clear');
	peer('/stream/on');
	sleep(3000);
	check('nothing is sent to the box before it asks', counted('box_joined') === 0 && counted('box_other') === 0, sh('nft list table netdev orbo_tv_test'));

	/* Home asks for the same channel at the same time. */
	system(`ip netns exec orbotvhome ucode ${HERE}/tvbox/udp.uc join ${HOME} ${JOINED} ${STREAM} 12 >/tmp/orbo-tv-home.txt 2>&1 &`);

	const got = watch('orbotvbox', ip, JOINED, 12);

	sleep(1500);
	check(`the box receives the channel it joined (${got} datagrams)`, got > 10, got);
	check('only that one', counted('box_joined') > 10 && counted('box_other') === 0, sh('nft list table netdev orbo_tv_test'));
	check('the device on Home that joined it receives nothing', trim(readfile('/tmp/orbo-tv-home.txt') ?? '') === '0', readfile('/tmp/orbo-tv-home.txt'));
	check('no TV stream leaves by a Home port', counted('home') === 0, counted('home'));

	/* 5. the wire ───────────────────────────────────────────────────── */

	const tv = filter(peer('/log') ?? [], (f) => f.vlan == 840), igmp = filter(tv, (f) => f.kind == 'igmp');

	check('the channel was asked for on VLAN 840', length(filter(igmp, (f) => JOINED in (f.groups ?? []))) > 0, igmp);
	check('and not the other one', !length(filter(igmp, (f) => OTHER in (f.groups ?? []))));
	check('everything there has priority 5', length(tv) > 0 && !length(filter(tv, (f) => f.pcp != 5)), filter(tv, (f) => f.pcp != 5)[0]);
	check('IGMP comes from the fixed address', !length(filter(igmp, (f) => f.ip_src != '192.168.255.254')), igmp[0]);
	printf('note other frames on VLAN 840: %J\n', uniq(sort(map(filter(tv, (f) => f.kind != 'igmp'), (f) => f.kind))));
	printf('note the channel was left: %J\n', length(filter(igmp, (f) => JOINED in (f.left ?? []))) > 0);

	/* the devices are made again: igmpproxy must not keep the old ones */
	sh('ifdown orbo_tv_up; sleep 2; ifup orbo_tv_up');
	wait_until('igmpproxy runs after the TV line came back', () => iface('orbo_tv_up')?.up && length(proxy()), 30);
	sleep(3000);
	check('and the channel too', watch('orbotvbox', ip, JOINED, 12) > 10);
	peer('/stream/off');
	sh('nft delete table netdev orbo_tv_test');

	/* 6. off ────────────────────────────────────────────────────────── */

	if (!change('port back to Home', 'orbo.ports', 'setRoles', { roles: roles('lan') }))
		return;

	gone('port back to Home');
	same_as(before, CONFIGS, 'port back to Home');

	if (!change('TV port again', 'orbo.ports', 'setRoles', { roles: roles('tv') }))
		return;

	wait_until('igmpproxy runs again', () => length(proxy()), 60);

	/* Straight to a provider without a TV service. The line does not answer it: only what is left matters. */
	if (!change('another provider', 'orbo.wan', 'setUplink', { uplink: { interface: 'wan2', proto: 'dhcp', sfr: {} } }))
		return;

	gone('another provider');
	check('the line is the new provider\'s', trim(sh('uci get orbo.provider_wan2.provider; uci get network.wan2.device')) == 'sfr\neth3');
	check('the port is a Home port again', call('orbo.ports', 'getRoles')?.roles?.tvb0 == 'lan');
}

try {
	run_test();
}
catch (e) {
	check(`no exception: ${e.message}\n${e.stacktrace?.[0]?.context}`, false);
}

if (failures)
	printf('note %s\n', sh(`logread | grep -v dropbear | tail -n 60; ip -d link show; ip rule; ip mroute; cat /var/etc/orbo-igmpproxy.conf; ls -l /etc/rc.d/*igmpproxy* /etc/rc.d/*orbo-tv*
		mwan3 status; uci show network; uci show mwan3; nft list tables; cat /tmp/orbo-tvbox.env; for d in /tmp/orbo/packages/jobs/*/; do tail -n 5 $d/log; done`));

peer('/stream/off');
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
