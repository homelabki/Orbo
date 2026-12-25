#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/reflector.uc`, exit 0 = pass.
// Takes about 2 minutes (one package download from the official feed).
//
// Casting and printers across networks (#362) against the real avahi, umdns, procd, netifd and fw4:
//   1. a Smart home network (bridge br-orbotv, zone iot) next to Home, with a "phone" on br-lan and a
//      "TV" on the other bridge (network namespaces speaking mDNS, tests/mdns/peer.uc)
//   2. before: the phone finds nothing; `orbo.packages install reflector` adds avahi without its service
//   3. on through orbo.apply (the ops the Firewall screen stages), reverted once, then kept: the phone
//      finds the TV and connects to it; the TV cannot connect to Home; other services do not cross;
//      <hostname>.local and Orbo's announcement still come from umdns, on Home only
//   4. a network that faces the internet in the list is never reflected to
//   5. off: avahi stops, nothing crosses, umdns still answers
// It removes the network, the package and its settings at the end.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, access, readfile } from 'fs';

const conn = ubus.connect();
const HERE = sourcepath(0, true);
const CONF = '/var/etc/orbo-avahi.conf';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function note(msg) {
	printf('note %s\n', msg);
}

function sh(cmd) {
	const p = popen(`{ ${cmd}; } 2>&1`, 'r');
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

const sid = conn.call('session', 'create', { timeout: 600 }).ubus_rpc_session;

conn.call('session', 'grant', {
	ubus_rpc_session: sid, scope: 'uci',
	objects: [['firewall', 'read'], ['firewall', 'write'], ['network', 'read'], ['network', 'write'], ['orbo', 'read'], ['orbo', 'write']],
});
conn.call('session', 'grant', {
	ubus_rpc_session: sid, scope: 'ubus',
	objects: [['orbo.apply', '*'], ['orbo.packages', '*'], ['orbo.reflector', '*']],
});

const call = (object, method, args) => conn.call(object, method, { ...(args ?? {}), ubus_rpc_session: sid });
const status = () => call('orbo.reflector', 'status');

function apply(what, ops, finish) {
	let s = call('orbo.apply', 'stage', { ops, label: what });

	if (!check(`${what}: staged`, s?.state == 'staged', s ?? conn.error()))
		return false;

	s = call('orbo.apply', 'apply', { timeout: 60 });
	check(`${what}: confirming`, s?.state == 'confirming', s);

	if (finish != null)
		finish();

	s = call('orbo.apply', finish != null ? 'revert' : 'keep');
	// A reverted change set stays staged: discard it, so the next one starts clean.
	if (finish != null) {
		check(`${what}: reverted`, s?.last?.outcome == 'reverted', s);
		s = call('orbo.apply', 'discard');
	}

	return check(`${what}: done`, s?.state == 'idle', s);
}

/* 1. two networks, a phone and a TV ──────────────────────────────────── */

const PHONE = '192.168.1.161', TV = '192.168.77.50';

function peer(ns, args) {
	return trim(sh(`ip netns exec ${ns} ucode ${HERE}/mdns/peer.uc ${args}`));
}

function device(ns, bridge, ip, gw) {
	const out = sh(join(' && ', [
		`ip netns add ${ns}`,
		`ip link add ${ns}0 type veth peer name ${ns}1`,
		`ip link set ${ns}1 netns ${ns}`,
		`ip link set ${ns}0 master ${bridge} up`,
		`ip netns exec ${ns} ip link set lo up`,
		`ip netns exec ${ns} ip addr add ${ip}/24 dev ${ns}1`,
		`ip netns exec ${ns} ip link set ${ns}1 up`,
		`ip netns exec ${ns} ip route add default via ${gw}`,
		'echo made',
	]));

	return check(`test device ${ns} on ${bridge}`, index(out, 'made') >= 0, out);
}

function clean_devices() {
	sh('for p in $(ps w | grep "[p]eer.uc serve" | awk \'{print $1}\'); do kill $p; done');
	sh('ip netns del orboph; ip netns del orbotv; ip link del orboph0; ip link del orbotv0');
}

if (index(sh('ip netns help'), 'add') < 0 || index(sh('ip link help'), 'veth') < 0 || !length(sh('modinfo veth 2>/dev/null')))
	note(`installing ip-full and kmod-veth: ${trim(sh('apk add ip-full kmod-veth | tail -n 1'))}`);

clean_devices();

const had_zone = !!length(filter(values(cursor().get_all('firewall') ?? {}), (s) => s['.type'] == 'zone' && s.name == 'iot'));
const had_net = cursor().get('network', 'iot') != null;

check('no Smart home network yet', !had_zone && !had_net);

apply('Smart home network', [
	{ op: 'add', config: 'network', type: 'device', name: 'orbo_br_tv', values: { name: 'br-orbotv', type: 'bridge', bridge_empty: '1' } },
	{ op: 'add', config: 'network', type: 'interface', name: 'iot', values: { device: 'br-orbotv', proto: 'static', ipaddr: '192.168.77.1/24' } },
	{ op: 'add', config: 'firewall', type: 'zone', name: 'orbo_iot', values: { name: 'iot', network: ['iot'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' } },
]);
wait_until('br-orbotv has its address', () => index(sh('ip -4 addr show dev br-orbotv'), '192.168.77.1/24') >= 0, 30);

device('orboph', 'br-lan', PHONE, '192.168.1.1');
device('orbotv', 'br-orbotv', TV, '192.168.77.1');
system(`ip netns exec orbotv ucode ${HERE}/mdns/peer.uc serve ${TV} 8009 orbo-tv >/tmp/orbo-tv.log 2>&1 &`);
system(`ip netns exec orboph ucode ${HERE}/mdns/peer.uc serve ${PHONE} 8010 orbo-phone >/tmp/orbo-phone.log 2>&1 &`);
sleep(2000);

let r = peer('orbotv', `ask ${TV} _googlecast._tcp.local 12 5 orbo-tv._googlecast`);
check('the TV answers on its own network', index(r, 'orbo-tv._googlecast._tcp.local') >= 0, [r, readfile('/tmp/orbo-tv.log')]);

/* 2. before, and the package ─────────────────────────────────────────── */

/** The service and, in the same answer or a later one, the address to connect to. */
const finds_tv = (seconds) => index(peer('orboph', `ask ${PHONE} _googlecast._tcp.local 12 ${seconds} orbo-tv._googlecast`), 'orbo-tv._googlecast._tcp.local') >= 0
	&& index(peer('orboph', `ask ${PHONE} orbo-tv.local 1 ${seconds} ${TV}`), `"${TV}"`) >= 0;

check('off: the phone does not find the TV', !finds_tv(4));
check('off: the phone cannot connect to the TV', peer('orboph', `connect ${TV} 8009`) == 'closed');

let st = status();
const had = st?.installed;

check('status: off', st?.enabled === false && st?.running === false && length(st?.networks) == 0, st);

if (!had) {
	const job = call('orbo.packages', 'install', { feature: 'reflector' });

	check('install started', job != null, conn.error());
	wait_until('avahi installed', () => status()?.installed, 120);
	sleep(2000);
	note(sh('apk list -I "*avahi*"'));
}

if (!access('/usr/sbin/avahi-daemon')) {
	note(sh('apk add --no-scripts avahi-nodbus-daemon | tail -n 5'));
	clean_devices();
	exit(1);
}

check("OpenWrt's avahi service is not enabled", system('/etc/init.d/avahi-daemon enabled') != 0);
check('nothing runs before it is turned on', sh('pidof avahi-daemon') == '');

/* 3. on ──────────────────────────────────────────────────────────────── */

const ON = [
	{ op: 'add', config: 'orbo', type: 'mdns', name: 'mdns', values: { reflect: '1', network: ['lan', 'iot'] } },
	{ op: 'add', config: 'firewall', type: 'rule', name: 'orbo_mdns_iot', values: { name: 'Allow-iot-mDNS', src: 'iot', proto: 'udp', dest_port: '5353', target: 'ACCEPT' } },
	{ op: 'add', config: 'firewall', type: 'forwarding', name: 'orbo_mdns_iot_fwd', values: { src: 'lan', dest: 'iot' } },
];
const has_rule = () => index(sh('nft list ruleset'), 'Allow-iot-mDNS') >= 0;

apply('Casting on, then revert', ON, () => wait_until('running before the revert', () => status()?.running, 20));
wait_until('reverted: avahi stopped', () => sh('pidof avahi-daemon') == '', 20);
wait_until('reverted: no rule left', () => !has_rule(), 20);
check('reverted: avahi config removed', !access(CONF));

apply('Casting on', ON);
wait_until('avahi running', () => status()?.running, 20);
st = status();
check('status: Home and Smart home', sprintf('%J', st?.networks) == '[ "lan", "iot" ]', st);
wait_until('the firewall lets mDNS in', has_rule, 20);
// The service restarts umdns once avahi listens.
sleep(8000);
note(sh('grep ":14E9 " /proc/net/udp; logread | grep -i avahi | tail -n 12'));

check('on: the phone finds the TV', finds_tv(12), sh(`cat ${CONF}`));
check('on: the phone connects to the TV', peer('orboph', `connect ${TV} 8009`) == 'open');
check('on: the TV cannot connect to Home', peer('orbotv', `connect ${PHONE} 8010`) == 'closed');

r = peer('orboph', `ask ${PHONE} _http._tcp.local 12 6`);
// Names and addresses do cross (avahi filters services only).
check('on: other services do not cross', index(r, 'orbo-tv-web') < 0 && index(r, 'orbo-phone-web') >= 0, r);
check("on: Orbo is still announced at Home", index(r, '8888') >= 0, r);

r = peer('orbotv', `ask ${TV} _http._tcp.local 12 6`);
check('on: Orbo is not announced on Smart home', index(r, '8888') < 0, r);

const host = lc(trim(readfile('/proc/sys/kernel/hostname')));
const named = () => peer('orboph', `ask ${PHONE} ${host}.local 1 5 192.168.1.1`);

r = named();
check(`on: ${host}.local answers by multicast`, index(r, `"${host}.local"`) >= 0 && index(r, '"192.168.1.1"') >= 0, r);
r = sh(`ip netns exec orboph ucode ${HERE}/mdns/query.uc 192.168.1.1 ${host}.local 1`);
check(`on: ${host}.local answers a direct question`, index(r, '"192.168.1.1"') >= 0, r);
check('avahi publishes no name of its own', !match(r, /-2\.local/) && index(sh('logread | grep avahi'), 'Host name conflict') < 0);

/* 4. never the internet side ─────────────────────────────────────────── */

const conf = readfile(CONF);

check('reflected devices', index(conf ?? '', '\nallow-interfaces=br-lan,br-orbotv\n') >= 0, conf);
sh('uci add_list orbo.mdns.network=wan; uci add_list orbo.mdns.network=wan6; /usr/libexec/orbo-reflector conf');
check('wan in the list is ignored', readfile(CONF) == conf, readfile(CONF));
sh('uci revert orbo');

/* 5. off ─────────────────────────────────────────────────────────────── */

apply('Casting off', [
	{ op: 'set', config: 'orbo', section: 'mdns', values: { reflect: '0' } },
	{ op: 'delete', config: 'firewall', section: 'orbo_mdns_iot' },
	{ op: 'delete', config: 'firewall', section: 'orbo_mdns_iot_fwd' },
]);
wait_until('off: avahi stopped', () => sh('pidof avahi-daemon') == '', 20);
wait_until('off: no rule left', () => !has_rule(), 20);
check('off: avahi config removed', !access(CONF));
check('off: the phone does not find the TV any more', !finds_tv(4));
r = named();
check(`off: ${host}.local still answers`, index(r, '"192.168.1.1"') >= 0, r);

/* cleanup ────────────────────────────────────────────────────────────── */

clean_devices();
apply('Smart home network removed', [
	{ op: 'delete', config: 'orbo', section: 'mdns' },
	{ op: 'delete', config: 'firewall', section: 'orbo_iot' },
	{ op: 'delete', config: 'network', section: 'iot' },
	{ op: 'delete', config: 'network', section: 'orbo_br_tv' },
]);

if (!had) {
	note(sh('apk del avahi-nodbus-daemon | tail -n 2'));
	sh('rm -rf /etc/avahi');
	check('status after removal', status()?.installed === false);
}

conn.call('session', 'destroy', { ubus_rpc_session: sid });
printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
