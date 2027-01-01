#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): the Orange profile (#425) on a fourth network card (eth3)
// whose other end is tests/integration/orange-peer.py on the host. The peer answers on VLAN 832 only and
// writes down every frame as it arrives: tag, priority, DSCP, DHCP options. This test
//   1. sets eth3 up as `wan2`, turns the profile on through orbo.wan setUplink and orbo.apply, with a made-up login
//   2. checks the DHCPv4 and DHCPv6 options and the priority of each kind of frame on the wire, then of
//      ordinary and forwarded traffic, marked by the sender or not
//   3. takes each DHCP client's interface down while its setup script runs (#435): the log must not hold the value
//   4. has the peer refuse the line and reads the reason in orbo.wan status
//   5. goes back to plain DHCP and checks that nothing is left
// It says nothing about a real Orange line, which nobody here has tried.
// Needs ORBO_TEST_ORANGE (the peer's HTTP address), ip-full and kmod-veth (run.sh). Restores the configs.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, stat } from 'fs';
import * as O from 'orbo.orange';

const PEER = getenv('ORBO_TEST_ORANGE');
const conn = ubus.connect();
const LOGIN = 'fti/abc1234', PASSWORD = 'xyz9876', MAC = '02:11:22:aa:bb:cc', HEX = '021122aabbcc';
const DEV = 'eth3.832';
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

const of = (log, kind) => filter(log, (f) => f.kind == kind);
const iface = (id) => conn.call('network.interface', 'status', { interface: id });
const tables = () => sh('nft list tables netdev');

/** Every frame has this priority (and there is at least one). */
function all_pcp(name, frames, pcp) {
	check(`${name}: priority ${pcp} (${length(frames)} frames)`,
		length(frames) > 0 && !length(filter(frames, (f) => f.pcp != pcp || f.vlan != 832)), slice(filter(frames, (f) => f.pcp != pcp), 0, 3));
}

if (!check('the peer answers', PEER && type(peer('/mode/ok')) == 'array') || !check('eth3 exists', stat('/sys/class/net/eth3') != null))
	exit(1);

const CONFIGS = ['network', 'firewall', 'orbo'], saved = {};

for (let c in CONFIGS)
	saved[c] = readfile(`/etc/config/${c}`);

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

	const text = sprintf('%J %J', s, conn.call('orbo.apply', 'diff', { ubus_rpc_session: sid }));

	check('neither the password nor the value is in what is shown', index(text, PASSWORD) < 0 && index(text, hexenc(LOGIN)) < 0);
	conn.call('orbo.apply', 'apply', { timeout: 120, ubus_rpc_session: sid });

	const st = wait_until('waiting for Keep', () => {
		const x = conn.call('orbo.apply', 'status', { ubus_rpc_session: sid });

		return x?.state == 'confirming' && !length(filter(x.checks ?? [], (c) => c.status == 'pending')) ? x : null;
	}, 60);

	const k = conn.call('orbo.apply', 'keep', { ubus_rpc_session: sid });

	return check('applied and kept', st && k && !k.error, k ?? conn.error());
}

/** The lines of the system log that hold one of `secrets`, with every one of them masked. */
function log_leaks(secrets) {
	const out = [];

	for (let line in split(sh('logread'), '\n')) {
		let clean = line;

		for (let s in secrets)
			clean = join('<SECRET>', split(clean, s));

		if (clean != line)
			push(out, substr(clean, 0, 900));
	}

	return out;
}

const SHIM = '/tmp/orange-ubus';

/**
 * Takes `interface` down while its setup script runs, at the worst moment: the script has started `ubus` to ask
 * netifd for the DHCP client, so netifd refuses the call (#435). By itself this needs luck. Here a script stands
 * in for `ubus`: it stops the setup script (netifd waits 1 s before killing it, and reads its output until then),
 * takes the interface down, then makes the call unchanged.
 */
function down_during_setup(interface) {
	sh(`mkdir -p ${SHIM}; cp /bin/ubus ${SHIM}/real`);
	writefile(`${SHIM}/shim`, `#!/bin/sh
case "$*" in
	*notify_proto*'"command"'*'"interface": "${interface}"'*)
		rm ${SHIM}/armed 2>/dev/null && {
			kill -STOP $PPID
			${SHIM}/real call network.interface.${interface} down
			${SHIM}/real "$@"
			rc=$?
			echo $rc >${SHIM}/done
			exit $rc
		}
		;;
esac
exec ${SHIM}/real "$@"
`);
	sh(`chmod +x ${SHIM}/shim; ifdown ${interface}; sleep 2; rm -f ${SHIM}/done; touch ${SHIM}/armed; logger -t orange-test 'down during setup: ${interface}'
		mount --bind ${SHIM}/shim /bin/ubus; ${SHIM}/real call network.interface.${interface} up`);

	const rc = wait_until(`${interface}: the setup script asks for its DHCP client`, () => trim(readfile(`${SHIM}/done`) ?? '') || null, 20);

	sh('umount /bin/ubus');
	sleep(2000);

	const log = split(sh('logread'), `down during setup: ${interface}`);
	const line = filter(split(log[length(log) - 1], '\n'), (l) => index(l, 'Command failed') > 0 && index(l, '"command"') > 0)[0];

	sh(`rm -rf ${SHIM}`);
	check(`${interface}: netifd refused the call, and the log says so`, rc && rc != '0' && line != null, { rc, line: line != null });
	check(`${interface}: what netifd refused is the command of the line's own protocol`, index(line ?? '', 'orbo-dhcp-client') > 0, line != null);
}

function run_test() {
	/* eth3 as wan2, plain DHCP: the peer does not answer outside VLAN 832. */
	sh(`uci set network.wan2=interface; uci set network.wan2.proto=dhcp; uci set network.wan2.device=eth3; uci set network.wan2.metric=20;
		uci commit network`);

	const c0 = cursor();

	c0.foreach('firewall', 'zone', (z) => {
		if (z.name == 'wan')
			sh(`uci add_list firewall.${z['.name']}.network=wan2; uci commit firewall`);
	});
	sh('ubus call network reload; /etc/init.d/firewall reload');
	sleep(2000);

	const before = cursor();
	const plain = { network: before.get_all('network'), firewall: before.get_all('firewall'), orbo: before.get_all('orbo') };

	check('this kernel has the egress hook', system(`printf '%s' '${trim(O.NFT_PROBE)}' | nft -c -f -`) == 0);
	peer('/clear');

	/* 1. on ─────────────────────────────────────────────────────────── */

	if (!change({ interface: 'wan2', proto: 'dhcp', orange: { username: LOGIN, password: PASSWORD, macaddr: MAC } }))
		return;

	const up = wait_until('DHCPv4 lease on VLAN 832', () => {
		const s = iface('wan2');

		return s?.up && s['ipv4-address']?.[0]?.address == '90.0.0.77' ? s : null;
	}, 60);
	const up6 = wait_until('DHCPv6 prefix', () => {
		const s = iface('wan26');

		return s?.up && length(s['ipv6-prefix']) ? s : null;
	}, 60);

	check('the /56 is delegated', up6?.['ipv6-prefix']?.[0]?.address == '2001:db8:aa00::' && up6['ipv6-prefix'][0].mask == 56, up6?.['ipv6-prefix']);
	check('on the VLAN device, with the Livebox MAC address', up?.l3_device == DEV && trim(readfile(`/sys/class/net/${DEV}/address`) ?? '') == MAC, up?.l3_device);
	check('the priority rules are loaded', index(sh('nft list table netdev orbo_orange_wan2'), `"${DEV}"`) > 0);

	/* 2. the wire ───────────────────────────────────────────────────── */

	let log = peer('/log');
	const v4 = of(log, 'dhcp4'), v6 = of(log, 'dhcp6');

	all_pcp('DHCPv4, from the first packet', v4, 6);
	all_pcp('DHCPv6, from the first packet', v6, 6);
	all_pcp('router solicitations', of(log, 'rs'), 6);
	check('every tagged frame has the Livebox MAC address', !length(filter(log, (f) => f.vlan == 832 && f.src != HEX)), filter(log, (f) => f.vlan == 832 && f.src != HEX)[0]);

	const net = cursor().get_all('network');
	const auth = O.stored_auth({ network: net, orbo: cursor().get_all('orbo') }, 'wan2');

	check('the value is stored, the password is not', auth && index(readfile('/etc/config/network') + readfile('/etc/config/orbo'), PASSWORD) < 0);

	const salt = hexdec(substr(auth, 2 * (20 + 13 + 2), 32)), id = hexdec(substr(auth, 2 * (20 + 13 + 18 + 2), 2));

	check('its MD5 is right, by md5sum', index(sh(`printf '%s' '${id}${PASSWORD}${salt}' | md5sum`), substr(auth, -32)) == 0);

	const d = filter(v4, (f) => f.type == 1)[0], r = filter(v4, (f) => f.type == 3)[0];

	for (let f in [d, r]) {
		const o = f?.options ?? {}, n = f?.type == 1 ? 'DISCOVER' : 'REQUEST';

		check(`${n}: vendor class sagem`, o['60'] == hexenc('sagem'), o['60']);
		check(`${n}: client identifier 01 + MAC`, o['61'] == `01${HEX}`, o['61']);
		check(`${n}: user class`, o['77'] == '2b' + hexenc('FSVDSL_livebox.Internet.softathome.Livebox6'), o['77']);
		check(`${n}: authentication`, o['90'] == auth);
		check(`${n}: asks for 1 3 6 15 28 51 58 59 90 119 125`, o['55'] == '0103060f1c333a3b5a777d', o['55']);
		check(`${n}: no hostname, broadcast flag`, o['12'] == null && o['81'] == null && f?.broadcast === true, keys(o));
		check(`${n}: DSCP 0`, f?.dscp == 0 && f?.ok, f?.dscp);
	}

	const s6 = filter(v6, (f) => f.type == 1)[0], r6 = filter(v6, (f) => f.type == 3)[0];

	for (let f in [s6, r6]) {
		const o = f?.options ?? {}, n = f?.type == 1 ? 'SOLICIT' : 'DHCPv6 REQUEST';

		check(`${n}: DUID 00030001 + MAC`, o['1'] == `00030001${HEX}`, o['1']);
		check(`${n}: authentication, the same as DHCPv4`, o['11'] == auth);
		check(`${n}: user class`, o['15'] == '002b' + hexenc('FSVDSL_livebox.Internet.softathome.Livebox6'), o['15']);
		check(`${n}: vendor class`, o['16'] == '0000040e0005736167656d', o['16']);
		check(`${n}: vendor options`, o['17'] == '000005580006000e495056365f524551554553544544', o['17']);
		check(`${n}: a prefix, no address; no rapid commit, FQDN or reconfigure`,
			o['25'] != null && o['3'] == null && o['14'] == null && o['39'] == null && o['20'] == null, keys(o));
		check(`${n}: asks for 17, 23 and 24`, match(o['6'] ?? '', /0011/) && match(o['6'], /0017/) && match(o['6'], /0018/), o['6']);
	}

	printf('note options of the SOLICIT: %J\n', s6?.options?.['6']);

	/* ordinary traffic */
	sh(`ip route add 198.51.100.0/24 via 90.0.0.1 dev ${DEV}; ip rule add pref 1 to 198.51.100.0/24 lookup main; ip neigh flush dev ${DEV}`);
	peer('/clear');
	check('ping through the line', system('ping -c 3 -W 2 198.51.100.1 >/dev/null 2>&1') == 0);
	sh(`ping -6 -c 3 -W 2 fe80::fe%${DEV}`);

	/* a device behind the router marks its own packets: DSCP 4 (TOS 0x10) makes the kernel give them priority 6 */
	sh(`ip netns add orange_lan; ip link add oc0 type veth peer name oc1; ip link set oc1 netns orange_lan; ip link set oc0 master br-lan up;
		ip netns exec orange_lan ip addr add 192.168.1.77/24 dev oc1; ip netns exec orange_lan ip link set oc1 up;
		ip netns exec orange_lan ip route add default via 192.168.1.1;
		nft 'table inet orange_test { chain p { type filter hook prerouting priority -200; ip saddr 192.168.1.77 ip dscp set 4; }; }'`);
	sleep(3000);
	check('ping from a device on the LAN', system('ip netns exec orange_lan ping -c 3 -W 2 198.51.100.2 >/dev/null 2>&1') == 0,
		sh('ip netns exec orange_lan ip a; ip route get 198.51.100.2; ip rule; bridge link'));

	log = peer('/log');
	all_pcp('ARP', of(log, 'arp'), 6);
	all_pcp('neighbour solicitations', of(log, 'ns'), 6);
	all_pcp('IPv6 ping', of(log, 'ping6'), 0);

	const own = filter(log, (f) => f.dst == '198.51.100.1'), fwd = filter(log, (f) => f.dst == '198.51.100.2');

	all_pcp('ping of the router', own, 0);
	all_pcp('forwarded, marked by the device', fwd, 0);
	check('forwarded: DSCP back to 0, checksum right', length(fwd) && !length(filter(fwd, (f) => f.dscp != 0 || !f.ok)), fwd[0]);

	/* the test would see it if the rules did nothing */
	sh('nft delete table netdev orbo_orange_wan2');
	peer('/clear');
	sh('ip netns exec orange_lan ping -c 2 -W 2 198.51.100.2');

	const bare = filter(peer('/log'), (f) => f.dst == '198.51.100.2')[0];

	check('without the rules the same packets leave marked (control)', bare?.pcp == 6 && bare?.dscp == 4, bare);
	check('sync loads missing rules', system('/usr/libexec/orbo-orange sync') == 0 && index(tables(), 'orbo_orange_wan2') > 0);
	sh('/etc/init.d/firewall restart');
	check('a firewall restart leaves them', index(tables(), 'orbo_orange_wan2') > 0, tables());

	/* 3. down while the setup script runs (#435) ─────────────────────── */

	const secrets = [PASSWORD, auth, substr(auth, -32)];

	for (let i in ['wan2', 'wan26']) {
		down_during_setup(i);

		const leaks = log_leaks(secrets);

		check(`${i} down during its setup: the log has no secret`, !length(leaks), leaks);
	}

	sh('ifup wan2; ifup wan26');
	wait_until('both are back', () => iface('wan2')?.up && iface('wan26')?.up, 60);

	/* a renewal sends the value too */
	peer('/clear');
	sh('ubus call network.interface.wan2 renew; ubus call network.interface.wan26 renew');

	const asked = wait_until('both renew', () => {
		const l = peer('/log'), a = filter(of(l, 'dhcp4'), (f) => f.type == 3)[0], b = filter(of(l, 'dhcp6'), (f) => f.type == 5)[0];

		return a && b ? [a, b] : null;
	}, 30);

	check('a renewal is authenticated, DHCPv4 and DHCPv6', asked?.[0]?.options?.['90'] == auth && asked?.[1]?.options?.['11'] == auth, map(asked ?? [], (f) => keys(f.options)));
	check('both stay up', iface('wan2')?.up && iface('wan26')?.up);

	/* 4. refused ────────────────────────────────────────────────────── */

	peer('/mode/refuse');
	sh('ifdown wan2; ifdown wan26; sleep 1; ifup wan2; ifup wan26');

	const refused = wait_until('refused lease', () => {
		const u = filter(conn.call('orbo.wan', 'status')?.uplinks ?? [], (x) => x.interface == 'wan2')[0];

		return u?.refused ? u : null;
	}, 60);

	check('status: Orange refuses, with its code', refused?.provider == 'orange' && refused.refused.code == '0201', refused);
	peer('/mode/ok');

	/* orbo removed: OpenWrt's own protocols take over, with the value (not run here: they can log it) */
	const config = readfile('/etc/config/network');

	sh('/usr/libexec/orbo-orange release');

	const left = cursor().get_all('network');

	check('released: dhcp and dhcpv6 with every option', left.wan2?.proto == 'dhcp' && left.wan26?.proto == 'dhcpv6' && left.wan2.secretopts == null &&
		left.wan26.secretopts == null && `90:${auth}` in left.wan2.sendopts && `11:${auth}` in left.wan26.sendopts, [left.wan2?.proto, left.wan26?.proto]);
	writefile('/etc/config/network', config);

	/* netifd as it is after orbo was installed without a restart: it does not know the protocols */
	const known = () => conn.call('network', 'get_proto_handlers')?.orbo_dhcp != null;
	const HANDLER = '/lib/netifd/proto/orbo-dhcp.sh';

	check('netifd knows the protocol', known());
	// Down first: without its handler the line could not be taken down, and its VLAN device would stay behind.
	sh('ifdown wan2; ifdown wan26');
	wait_until('the line is down', () => !stat(`/sys/class/net/${DEV}`), 30);
	sh(`mv ${HANDLER} /tmp/orbo-dhcp.sh; /etc/init.d/network restart`);
	sleep(5000);
	wait_until('the LAN is back', () => iface('lan')?.up, 60);
	sh(`mv /tmp/orbo-dhcp.sh ${HANDLER}`);
	check('netifd does not know the protocol any more', !known());

	/* an edit without the password keeps the value; applying it restarts the network, for netifd to load them */
	if (change({ interface: 'wan2', name: 'Fiber', proto: 'dhcp', orange: { username: LOGIN, macaddr: MAC } }))
		check('an edit without a password keeps the value', O.stored_auth({ network: cursor().get_all('network'), orbo: cursor().get_all('orbo') }, 'wan2') == auth);

	wait_until('netifd knows the protocol again, by itself', known, 30);
	wait_until('the line is back', () => iface('wan2')?.up && iface('wan26')?.up, 60);

	/* 5. off ────────────────────────────────────────────────────────── */

	if (!change({ interface: 'wan2', proto: 'dhcp' }))
		return;

	wait_until('the VLAN device is gone', () => !stat(`/sys/class/net/${DEV}`), 30);
	wait_until('the priority rules are gone', () => index(tables(), 'orbo_orange') < 0, 30);

	const c1 = cursor(), now = c1.get_all('network');

	for (let name in keys({ ...now, ...plain.network })) {
		const a = { ...plain.network[name] }, b = { ...now[name] };

		delete a['.index'];
		delete b['.index'];
		check(`network.${name} is as before`, sprintf('%J', sort(map(keys(a), (k) => [k, a[k]]), (x, y) => x[0] < y[0] ? -1 : 1)) ==
			sprintf('%J', sort(map(keys(b), (k) => [k, b[k]]), (x, y) => x[0] < y[0] ? -1 : 1)), { before: a, now: b });
	}

	check('orbo.provider_wan2 is gone', c1.get('orbo', 'provider_wan2') == null);
	check('the wan zone is as before', index(readfile('/etc/config/firewall'), 'wan26') < 0);
	check('no answer of the line is kept', !stat('/var/run/orbo/orange-wan2.v4') && !stat('/var/run/orbo/orange-wan2.v6'));

	const leaks = log_leaks(secrets);

	check('the log has no secret', !length(leaks), leaks);
}

try {
	run_test();
}
catch (e) {
	check(`no exception: ${e.message}\n${e.stacktrace?.[0]?.context}`, false);
}

if (failures)
	printf('note %s\n%s\n%s\n', sh('logread | tail -n 60'), sh('ip -d link show; nft list tables; ifstatus wan2; ifstatus wan26'), sprintf('%.4000J', slice(peer('/log'), -30)));

peer('/mode/ok');
sh(`umount /bin/ubus; rm -rf ${SHIM}; [ ! -e /tmp/orbo-dhcp.sh ] || mv /tmp/orbo-dhcp.sh /lib/netifd/proto/`);
sh(`nft delete table inet orange_test; ip netns del orange_lan; ip link del oc0; ip rule del pref 1; ip route del 198.51.100.0/24`);

for (let c in CONFIGS)
	writefile(`/etc/config/${c}`, saved[c]);

sh('ubus call network reload; /etc/init.d/firewall reload; /usr/libexec/orbo-orange sync');
sleep(3000);
printf(failures ? '%d checks failed\n' : 'all checks passed\n', failures);
exit(failures ? 1 : 0);
