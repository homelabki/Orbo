#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/events.uc`, exit 0 = pass.
// Takes about a minute (WAN goes down and up once).
//
// The event recorder (#63) end to end, with the real procd, netifd, dnsmasq, logd and rpcd:
//   1. installation: plugin, hotplug hooks, dnsmasq calls its dhcp-script
//   2. ifdown/ifup wan → interface events (netifd → hotplug.d/iface → orbo-event)
//   3. dhcp and net hotplug through procd's hotplug.<subsystem> objects
//   4. an apply that is kept → apply events (orbo.apply → state transition hook)
//   5. logd lines (firewall, mwan3, usteer) → events on demand, firewall blocks grouped
//   6. concurrent writers lose nothing; 3000 events later the buffer is still ≤ 2 × 32 KiB

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, stat, glob, unlink } from 'fs';
import * as fs from 'fs';
import * as EL from 'orbo.eventlog';

const conn = ubus.connect();
const DIR = '/tmp/orbo/events';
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
	return trim(out ?? '');
}

function list(args) {
	return conn.call('orbo.events', 'list', args ?? {});
}

function wait_for(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	check(`${what} within ${seconds} s`, false);
	return null;
}

function find(args, pred) {
	const r = list(args);

	for (let e in r?.events ?? [])
		if (pred(e))
			return e;

	return null;
}

const since = time() - 1;

/* 1. installation ────────────────────────────────────────────────────── */

check('ubus object orbo.events', index(sh("ubus list 'orbo.*'"), 'orbo.events') >= 0);
check('writer installed and executable', stat('/usr/libexec/orbo-event')?.perm?.user_exec == true);

for (let s in ['iface', 'dhcp', 'net'])
	check(`hotplug hook ${s}`, stat(`/etc/hotplug.d/${s}/90-orbo-events`)?.type == 'file');

check('dnsmasq runs with --dhcp-script (hooks seen at its start)',
	length(filter(glob('/var/etc/dnsmasq.conf.*') ?? [], (f) => index(readfile(f) ?? '', 'dhcp-script=') >= 0)) > 0);

let r = list();
check('list answers', type(r?.events) == 'array' && type(r?.more) == 'bool', r);
check('invalid filter → invalid', list({ type: ['nope'] }) == null);
r = conn.call('orbo.events', 'summary', {});
check('summary answers', type(r?.total) == 'int' && type(r?.alerts) == 'array', r);

/* 2. ifdown / ifup ──────────────────────────────────────────────────── */

const wan_up = () => conn.call('network.interface.wan', 'status', {})?.up == true;

if (check('wan is up before the test', wait_for('wan up', wan_up, 60))) {
	sh('ifdown wan');

	const down = wait_for('ifdown event', () => find({ type: ['interface'], since },
		(e) => e.key == 'events.iface.down' && e.iface == 'wan'), 20);

	check('ifdown wan → events.iface.down (warning)', down?.severity == 'warning' && down?.params?.iface == 'wan', down);

	sh('ifup wan');

	const up = wait_for('ifup event', () => find({ type: ['interface'], since },
		(e) => e.key == 'events.iface.up' && e.iface == 'wan'), 60);

	check('ifup wan → events.iface.up (success)', up?.severity == 'success' && length(up?.params?.device ?? '') > 0, up);
	check('wan is up again', wait_for('wan up again', wan_up, 60));
}

/* 3. dhcp and net hotplug via procd ─────────────────────────────────── */

const MAC = '02:00:00:00:63:01';

conn.call('hotplug.dhcp', 'call', { env: ['ACTION=add', `MACADDR=${MAC}`, 'IPADDR=192.168.1.163', 'HOSTNAME=orbo-test', 'DNSMASQ_INTERFACE=br-lan'] });
conn.call('hotplug.dhcp', 'call', { env: ['ACTION=update', `MACADDR=${MAC}`, 'IPADDR=192.168.1.163', 'HOSTNAME=orbo-test'] });

const lease = wait_for('dhcp event', () => find({ client: MAC, since }, (e) => e.type == 'dhcp'), 15);

check('dhcp add → events.dhcp.lease with the client', lease?.key == 'events.dhcp.lease' && lease?.mac == MAC &&
	lease?.params?.ip == '192.168.1.163' && lease?.params?.name == 'orbo-test', lease);
sleep(1000);
check('dhcp update (renewal) is not recorded', length(list({ client: MAC, since })?.events ?? []) == 1);

conn.call('hotplug.net', 'call', { env: ['ACTION=add', 'INTERFACE=orbotest0'] });

const dev = wait_for('net event', () => find({ type: ['device'], since }, (e) => e.params?.device == 'orbotest0'), 15);

check('net add → events.net.added', dev?.key == 'events.net.added', dev);

/* 4. an apply that is kept ──────────────────────────────────────────── */

function session() {
	const sid = conn.call('session', 'create', { timeout: 300 }).ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*']] });
	return sid;
}

const A = session();
const apply = (m, args) => conn.call('orbo.apply', m, { ...(args ?? {}), ubus_rpc_session: A });

let sys = null;
cursor().foreach('system', 'system', (s) => { sys ??= s['.name']; });

const before = cursor().get('system', sys, 'description');

apply('stage', { ops: [{ op: 'set', config: 'system', section: sys, values: { description: 'orbo-events-test' } }], label: 'Events test' });

let s = apply('apply', { timeout: 30 });
check('apply → confirming', s?.state == 'confirming', s);
s = apply('keep');
check('keep → idle, kept', s?.last?.outcome == 'kept', s);

const started = find({ type: ['apply'], since }, (e) => e.key == 'events.apply.started');
const kept = find({ type: ['apply'], since }, (e) => e.key == 'events.apply.kept');

check('apply → events.apply.started', started?.params?.changes == 1 && started?.params?.timeout == 30, started);
check('keep → events.apply.kept (success)', kept?.severity == 'success' && kept?.params?.changes == 1, kept);

apply('stage', { ops: before == null
	? [{ op: 'delete', config: 'system', section: sys, options: ['description'] }]
	: [{ op: 'set', config: 'system', section: sys, values: { description: before } }] });
apply('apply', { timeout: 30 });
s = apply('revert');
check('revert → events.apply.reverted', find({ type: ['apply'], since }, (e) => e.key == 'events.apply.reverted') != null, s);
apply('apply', { timeout: 30 });
apply('keep');
conn.call('session', 'destroy', { ubus_rpc_session: A });

/* 5. logd, parsed on demand ──────────────────────────────────────────── */

for (let i = 0; i < 3; i++)
	sh("logger -p kern.warn -t kernel 'drop wan in: IN=eth1 OUT= SRC=203.0.113.9 DST=10.0.2.15 LEN=60 PROTO=TCP SPT=4812 DPT=23 WINDOW=64240'");

sh("logger -p daemon.notice -t mwan3track 'Interface wan (eth1) is offline'");
sh("logger -p daemon.notice -t usteer '3c:22:fb:90:11:ae roamed to node Upstairs (5 GHz, -63 dBm)'");
sh("logger -p daemon.info -t dnsmasq-dhcp 'DHCPACK(br-lan) 192.168.1.61 d4:3a:2c:6e:55:18 Pixel-8'");

const fw = find({ type: ['firewall-block'], since }, (e) => e.params?.src == '203.0.113.9');
check('3 firewall drops → one event with count 3', fw?.count == 3 && fw?.params?.port == 23 && fw?.key == 'events.firewall.blocked', fw);

const wan = find({ type: ['wan-failover'], since }, (e) => e.key == 'events.wan.offline');
check('mwan3track offline → events.wan.offline', wan?.iface == 'wan' && wan?.severity == 'warning', wan);

const roam = find({ client: '3C:22:FB:90:11:AE', since }, (e) => e.type == 'roam');
check('usteer roam → events.roam.moved, found by client', roam?.params?.node == 'Upstairs', roam);

check('logd events are not copied into the buffer', index(readfile(`${DIR}/log`) ?? '', '203.0.113.9') < 0);

const sum = conn.call('orbo.events', 'summary', { since });
check('summary counts them', sum?.by_type?.['firewall-block'] >= 1 && sum?.by_type?.apply >= 3 && length(sum?.alerts) >= 1, sum);

/* 6. concurrent writers, then the bound ──────────────────────────────── */

sh(`for w in 1 2 3 4; do ( for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do ` +
	`/usr/libexec/orbo-event record "{\\"type\\":\\"system\\",\\"key\\":\\"events.system.test\\",\\"params\\":{\\"w\\":$w,\\"i\\":$i}}"; done ) & done; wait`);

const conc = filter(list({ type: ['system'], since, limit: 500 })?.events ?? [], (e) => e.key == 'events.system.test');
const ids = {}, pairs = {};

for (let e in conc) {
	ids[e.id] = true;
	pairs[`${e.params.w}.${e.params.i}`] = true;
}

check('4 concurrent writers × 25 → 100 events, 100 distinct ids', length(conc) == 100 && length(ids) == 100 && length(pairs) == 100,
	{ events: length(conc), ids: length(ids) });

check('orbo-event refuses an invalid event', sh('/usr/libexec/orbo-event record \'{"type":"nope"}\' 2>/dev/null; echo $?') == '1');

// 3000 more, in process (spawning 3000 interpreters would take minutes under TCG).
const store = EL.create(fs, DIR);

for (let i = 0; i < 3000; i++)
	store.record({ type: 'system', key: 'events.system.test', params: { n: i, pad: 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx' } }, time());

const cur = stat(`${DIR}/log`)?.size ?? 0, old = stat(`${DIR}/log.1`)?.size ?? 0;

check(`each segment ≤ 32 KiB (log ${cur}, log.1 ${old} bytes)`, cur <= EL.SEGMENT && old <= EL.SEGMENT && old > 0);

const newest = list({ type: ['system'], limit: 1 })?.events?.[0];
check('the newest event is kept', newest?.params?.n == 2999, newest);

const n = length(store.read());
check(`a bounded number of events kept (${n})`, n > 100 && n < 1000);
check('the directory is private', sprintf('%o', stat(DIR)?.mode ?? 0) == '700');

const rss = +(match(readfile('/proc/meminfo') ?? '', /Shmem: *([0-9]+)/)?.[1] ?? 0);
printf('# tmpfs (Shmem) in use: %d kB; event buffer %d bytes\n', rss, cur + old);

// Leave the buffer small for whatever runs next.
unlink(`${DIR}/log.1`);
unlink(`${DIR}/log`);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
