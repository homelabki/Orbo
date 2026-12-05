#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/wan.uc`, exit 0 = pass.
// Takes about 3 minutes under TCG.
//
// The VM has two uplinks (tests/integration/lib.sh): eth1 = wan (QEMU user network 10.0.2.0/24)
// and eth2 = a second user network (10.0.3.0/24), unconfigured at boot. This test:
//   1. orbo.wan status / detect / wwanScan against the real netifd, udhcpc and rpcd
//   2. dual WAN failover built by the 'orbo.wan' generators, staged and kept through orbo.apply;
//      then the upstream of wan is cut (nftables drops everything leaving eth1, the link stays up,
//      as when an ISP fails behind its box): mwan3 marks wan offline and new connections leave
//      through wan2; the upstream comes back and wan takes over again
//   3. load balancing 3:1, checked in mwan3's own report
// It restores the original network, firewall, mwan3 and orbo configs at the end.
//
// mwan3 tracks each uplink by pinging QEMU's virtual gateway (10.0.2.2 / 10.0.3.2): it answers
// ICMP itself, while pings to the internet depend on the CI host allowing unprivileged ICMP. The
// plan's shared track_ip list is therefore overridden per interface after the generators ran.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, stat } from 'fs';
import * as W from 'orbo.wan';

const conn = ubus.connect();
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
	const p = popen(cmd, 'r');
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

	return check(`${what} within ${seconds} s`, false);
}

function session() {
	const s = conn.call('session', 'create', { timeout: 600 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.wan', '*']] });
	return sid;
}

function iface(name) {
	return conn.call('network.interface', 'status', { interface: name });
}

function track(id) {
	return trim(readfile(`/var/run/mwan3track/${id}/STATUS`) ?? '');
}

function uplink(st, id) {
	return filter(st?.uplinks ?? [], (u) => u.interface == id)[0];
}

function snapshot() {
	const c = cursor(), cfg = {};

	for (let config in ['network', 'wireless', 'firewall', 'mwan3', 'orbo'])
		cfg[config] = c.get_all(config);

	return cfg;
}

/** Builds the internet ops with the generators, overrides track_ip per uplink, stages, applies, keeps. */
function configure(sid, inet, label) {
	const b = W.builder(snapshot());	// = orbo.uciops builder, as the wizard uses

	W.internet_ops(b, inet, { wan: 'eth1', wan2: 'eth2' });
	b.set('mwan3', 'wan', { track_ip: ['10.0.2.2'] });
	b.set('mwan3', 'wan2', { track_ip: ['10.0.3.2'] });

	const ops = b.ops();
	let s = conn.call('orbo.apply', 'stage', { ops, label, ubus_rpc_session: sid });

	if (!check(`${label}: staged (${length(ops)} ops)`, s?.state == 'staged', { status: s, ops }))
		return false;

	s = conn.call('orbo.apply', 'apply', { timeout: 300, ubus_rpc_session: sid });
	check(`${label}: confirming`, s?.state == 'confirming', s);

	s = wait_until(`${label}: checks settle`, () => {
		const st = conn.call('orbo.apply', 'status', { ubus_rpc_session: sid });
		return st?.state != 'confirming' || !length(filter(st?.checks ?? [], (c) => c.status == 'pending')) ? st : null;
	}, 60);
	check(`${label}: no check failed`, s?.state == 'confirming' && !length(filter(s.checks ?? [], (c) => c.status == 'fail')), s);

	s = conn.call('orbo.apply', 'keep', { ubus_rpc_session: sid });
	return check(`${label}: kept`, s?.last?.outcome == 'kept', s);
}

function reach_ok() {
	// Router-originated pings to the internet go through mwan3's OUTPUT hook like any connection
	// (QEMU relays them when the CI host allows unprivileged ICMP; the stock mwan3 config tracks
	// wan the same way). No DNS involved.
	return system('ping -c 2 -W 3 1.1.1.1 >/dev/null 2>&1', 20000) == 0;
}

/** Waits for mwan3's own report of `policy` to match `re` (it rebuilds policies from hotplug). */
function report_matches(what, re) {
	return wait_until(what, () => {
		const r = sh('mwan3 status 2>&1');
		return match(r, re) ? r : null;
	}, 90);
}

function rx_bytes(dev) {
	return +trim(readfile(`/sys/class/net/${dev}/statistics/rx_bytes`) ?? '0');
}

const CONFIGS = ['network', 'firewall', 'mwan3', 'orbo'];
const saved = {};

for (let c in CONFIGS)
	saved[c] = readfile(`/etc/config/${c}`);

note(`mwan3 at start:\n${sh('mwan3 status 2>&1 | head -n 40')}`);

/* 1. status, detect, wwanScan ────────────────────────────────────────── */

check('the VM has a second uplink (eth2)', stat('/sys/class/net/eth2') != null);

let st = conn.call('orbo.wan', 'status');
const wan0 = uplink(st, 'wan');

check('status lists wan, up with an IPv4 address', wan0?.up && wan0?.ipv4?.address != null && wan0?.proto == 'dhcp', st);
check('status: no wan2 yet, no modems', uplink(st, 'wan2') == null && type(st?.modems) == 'array' && !length(st.modems), st);

const before = iface('wan');
let d = conn.call('orbo.wan', 'detect', { device: 'eth1' });

check('detect eth1 (the live wan): DHCP answered with the current lease',
	d?.carrier && d?.dhcp?.address == wan0?.ipv4?.address && d?.dhcp?.gateway == '10.0.2.2' && d?.suggested == 'dhcp', d);
check('detect eth1: no PPPoE concentrator on a DHCP network', d?.pppoe == null, d);

const after = iface('wan');

check('detect left wan alone (same address, still up, not restarted)',
	after?.up && after?.['ipv4-address']?.[0]?.address == before?.['ipv4-address']?.[0]?.address && after?.uptime >= before?.uptime, { before, after });

d = conn.call('orbo.wan', 'detect', { device: 'eth2' });
check('detect eth2 (unconfigured): DHCP answered on the second uplink', d?.carrier && match(d?.dhcp?.address ?? '', /^10\.0\.3\./) && d?.dhcp?.gateway == '10.0.3.2', d);
check('detect put eth2 back down', (hex(trim(readfile('/sys/class/net/eth2/flags') ?? '0x1')) & 1) == 0);
check('detect unknown device → not found', conn.call('orbo.wan', 'detect', { device: 'nope0' }) == null);

st = conn.call('orbo.wan', 'wwanScan', {});
check('wwanScan without radios → empty list', type(st?.results) == 'array' && !length(st.results), st);
check('wwanScan unknown radio → not found', conn.call('orbo.wan', 'wwanScan', { radio: 'radio9' }) == null);
// wwan band (#286)
st = conn.call('orbo.wan', 'wwanInfo', {});
check('wwanInfo without radios → not connected, no radios', st?.connected === false && type(st?.radios) == 'array' && !length(st.radios), st);
// sign-in check (#291)
st = conn.call('orbo.wan', 'portalWatch', {});
check('portalWatch without a Wi-Fi uplink → not failing', st?.failing === false && st?.check == null, st);

/* 2. dual WAN, failover ──────────────────────────────────────────────── */

const sid = session();
const FAILOVER = {
	mode: 'dual',
	uplinks: [{ interface: 'wan', name: 'Fiber', proto: 'dhcp' }, { interface: 'wan2', name: 'Cable', proto: 'dhcp' }],
	dual: {
		policy: 'failover',
		members: [{ interface: 'wan', metric: 1, weight: 1 }, { interface: 'wan2', metric: 2, weight: 1 }],
		track_ip: ['10.0.2.2'],
		interval: 1,
		down: 2,
	},
};

if (configure(sid, FAILOVER, 'Dual WAN failover')) {
	const c = cursor();

	check('network.wan2 on eth2, metric 20', c.get('network', 'wan2', 'device') == 'eth2' && c.get('network', 'wan2', 'metric') == '20');
	check('mwan3 policy failover', join(' ', c.get('mwan3', 'failover', 'use_member') ?? []) == 'wan_m1_w1 wan2_m2_w1' && c.get('mwan3', 'default_rule_v4', 'use_policy') == 'failover');

	wait_until('wan2 up', () => iface('wan2')?.up, 60);
	wait_until('mwan3 tracks both uplinks online', () => track('wan') == 'online' && track('wan2') == 'online', 90);

	st = conn.call('orbo.wan', 'status');
	check('status: failover, wan online, wan2 standby',
		st?.policy == 'failover' && uplink(st, 'wan')?.mwan3 == 'online' && uplink(st, 'wan2')?.mwan3 == 'standby' && uplink(st, 'wan2')?.name == 'Cable', st);

	const internet = reach_ok();

	if (!internet)
		note('no internet from the VM: the traffic checks below are skipped, mwan3 state is still checked');

	// Upstream of wan goes away; the link stays up, so only mwan3's tracking can notice.
	sh("nft add table inet orbo_wan_test && nft add chain inet orbo_wan_test out '{ type filter hook postrouting priority 300; }' && nft add rule inet orbo_wan_test out oifname eth1 drop");

	wait_until('mwan3 marks wan offline', () => track('wan') == 'offline', 60);
	st = conn.call('orbo.wan', 'status');
	check('status: wan offline, wan2 online', uplink(st, 'wan')?.mwan3 == 'offline' && uplink(st, 'wan2')?.mwan3 == 'online' && uplink(st, 'wan')?.up, st);

	if (!report_matches('mwan3: failover policy uses wan2 only', /failover:\n wan2 \(100%\)\n/))
		note(sh('mwan3 status 2>&1'));

	if (internet) {
		const rx = rx_bytes('eth2');

		check('new connections leave through wan2 while wan is down', reach_ok());
		check('… and their replies arrive on eth2', rx_bytes('eth2') - rx >= 2 * 98, { before: rx, after: rx_bytes('eth2') });
	}

	sh('nft delete table inet orbo_wan_test');

	wait_until('mwan3 marks wan online again', () => track('wan') == 'online', 60);
	st = conn.call('orbo.wan', 'status');
	check('status: wan back, wan2 standby again', uplink(st, 'wan')?.mwan3 == 'online' && uplink(st, 'wan2')?.mwan3 == 'standby', st);
	report_matches('mwan3: failover policy back on wan', /failover:\n wan \(100%\)\n/);

	if (internet)
		check('traffic flows through wan again', reach_ok());
}

/* 3. load balancing 3:1 ──────────────────────────────────────────────── */

const BALANCE = {
	...FAILOVER,
	dual: { ...FAILOVER.dual, policy: 'balance', members: [{ interface: 'wan', metric: 1, weight: 3 }, { interface: 'wan2', metric: 1, weight: 1 }] },
};

if (configure(sid, BALANCE, 'Dual WAN balance')) {
	const c = cursor();

	check('mwan3 policy balanced 3:1', join(' ', c.get('mwan3', 'balanced', 'use_member') ?? []) == 'wan_m1_w3 wan2_m1_w1'
		&& c.get('mwan3', 'default_rule_v4', 'use_policy') == 'balanced' && c.get('mwan3', 'balanced', 'last_resort') == 'default');

	wait_until('both uplinks online after the reload', () => track('wan') == 'online' && track('wan2') == 'online', 90);

	// mwan3 lists the members in no fixed order.
	if (!report_matches('mwan3 reports the 3:1 split', /balanced:\n( wan \(75%\)\n wan2 \(25%\)| wan2 \(25%\)\n wan \(75%\))\n/))
		note(sh('mwan3 status 2>&1'));

	st = conn.call('orbo.wan', 'status');
	check('status: balance, both online', st?.policy == 'balance' && uplink(st, 'wan')?.mwan3 == 'online' && uplink(st, 'wan2')?.mwan3 == 'online', st);
}

/* restore ────────────────────────────────────────────────────────────── */

conn.call('session', 'destroy', { ubus_rpc_session: sid });

for (let c in CONFIGS)
	if (saved[c] != null)
		writefile(`/etc/config/${c}`, saved[c]);

// netifd's reload only restarts the interfaces whose config changed, so lan (and the harness's
// SSH session on it) stays up.
system('ubus call network reload >/dev/null 2>&1; /etc/init.d/firewall reload >/dev/null 2>&1; /etc/init.d/mwan3 restart >/dev/null 2>&1');
wait_until('wan up again after restoring the configs', () => iface('wan')?.up, 90);
check('wan2 gone after restoring the configs', iface('wan2') == null);
wait_until('lan up after restoring the configs', () => iface('lan')?.up, 30);

// mwan3's restart (iptables, ipsets, one tracker per uplink) keeps a TCG guest busy for a while;
// let it finish so the harness's next SSH login (the next test) does not time out.
wait_until('mwan3 tracks wan again after restoring the configs', () => track('wan') == 'online', 90);
for (let i = 0; i < 90 && +split(readfile('/proc/loadavg') ?? '0', ' ')[0] >= 1.0; i++)
	sleep(1000);
sleep(5);

printf('%d failure(s)\n', failures);
exit(failures ? 1 : 0);
