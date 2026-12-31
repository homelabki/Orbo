#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): the Bouygues Telecom and SFR / RED profiles (#425) on eth3,
// whose other end is tests/integration/orange-peer.py on the host (see orange.uc). The peer only answers on the
// line's VLAN and to the line's vendor class, and writes down every frame as it arrives. This test
//   1. sets eth3 up as `wan2`: plain DHCP gets no answer from such a line
//   2. Bouygues: DHCP options and priorities on VLAN 100, and a renewal answered by another server
//   3. goes straight to SFR: untagged, a /31 with a private address, leases of 60 s. Renewals must make no event;
//      a server deaf to unicast must not cost the lease; a lost lease must come back by itself, without a storm
//   4. goes back to plain DHCP and checks that nothing is left
// It says nothing about a real Bouygues or SFR line, which nobody here has tried.
// Needs ORBO_TEST_ORANGE (the peer's HTTP address) and ip-full (run.sh). Restores the configs.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink, stat } from 'fs';
import * as V from 'orbo.providers';

const PEER = getenv('ORBO_TEST_ORANGE');
const conn = ubus.connect();
const MAC = '02:11:22:aa:bb:cc', HEX = '021122aabbcc';
// eth3's own (run.sh)
const OWN = '525400123459';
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

/** Every frame has this priority (and there is at least one). Null: no 802.1Q tag. */
function all_pcp(name, frames, pcp, vlan) {
	const bad = filter(frames, (f) => f.pcp != pcp || f.vlan != vlan);

	check(`${name}: ${vlan ? `VLAN ${vlan}, priority ${pcp}` : 'no tag'} (${length(frames)} frames)`, length(frames) > 0 && !length(bad), slice(bad, 0, 3));
}

/** Waits for the lease and the prefix of the line. */
function line_up(address, mask, prefix, bits) {
	const up = wait_until(`DHCPv4 lease of ${address}`, () => {
		const s = iface('wan2');

		return s?.up && s['ipv4-address']?.[0]?.address == address ? s : null;
	}, 60);
	const up6 = wait_until('DHCPv6 prefix', () => {
		const s = iface('wan26');

		return s?.up && length(s['ipv6-prefix']) ? s : null;
	}, 60);
	const p = up6?.['ipv6-prefix']?.[0];

	check(`address /${mask}, prefix /${bits}`, up?.['ipv4-address']?.[0]?.mask == mask && p?.address == prefix && p.mask == bits, [up?.['ipv4-address'], p]);
	return up;
}

/** The answered DHCPv4 renewals in the peer's log. */
const renewals = () => filter(of(peer('/log'), 'dhcp4'), (f) => f.renew && f.answered);
const uplink = () => filter(conn.call('orbo.wan', 'status')?.uplinks ?? [], (x) => x.interface == 'wan2')[0];
const events = () => length(filter(split(sh('cat /tmp/orbo/events/log.1 /tmp/orbo/events/log 2>/dev/null'), '\n'), (l) => index(l, 'wan2') >= 0));

const HOOK = '/etc/hotplug.d/iface/99-orbo-test', HOOK_LOG = '/tmp/orbo-test-hotplug';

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

	conn.call('orbo.apply', 'apply', { timeout: 120, ubus_rpc_session: sid });

	const st = wait_until('waiting for Keep', () => {
		const x = conn.call('orbo.apply', 'status', { ubus_rpc_session: sid });

		return x?.state == 'confirming' && !length(filter(x.checks ?? [], (c) => c.status == 'pending')) ? x : null;
	}, 60);

	const k = conn.call('orbo.apply', 'keep', { ubus_rpc_session: sid });

	return check('applied and kept', st && k && !k.error, k ?? conn.error());
}

function run_test() {
	/* 1. eth3 as wan2, plain DHCP ─────────────────────────────────────── */

	peer('/line/sfr');
	peer('/clear');
	sh(`uci set network.wan2=interface; uci set network.wan2.proto=dhcp; uci set network.wan2.device=eth3; uci set network.wan2.metric=20;
		uci commit network`);

	const c0 = cursor();

	c0.foreach('firewall', 'zone', (z) => {
		if (z.name == 'wan')
			sh(`uci add_list firewall.${z['.name']}.network=wan2; uci commit firewall`);
	});
	sh('ubus call network reload; /etc/init.d/firewall reload');
	wait_until('a plain DISCOVER', () => length(of(peer('/log'), 'dhcp4')), 20);
	check('plain DHCP gets no answer from this line', !iface('wan2')?.up && !length(filter(peer('/log'), (f) => f.answered)));

	const before = cursor();
	const plain = { network: before.get_all('network'), firewall: before.get_all('firewall') };

	/* 2. Bouygues ─────────────────────────────────────────────────────── */

	peer('/line/bouygues');
	peer('/clear');

	if (!change({ interface: 'wan2', proto: 'dhcp', bouygues: { macaddr: MAC } }))
		return;

	const up = line_up('89.0.0.77', 24, '2001:db8:bb00::', 60);

	check('on the VLAN device, with the MAC address of the Bbox', up?.l3_device == 'eth3.100' && trim(readfile('/sys/class/net/eth3.100/address') ?? '') == MAC, up?.l3_device);
	check('the priority rules are loaded', index(sh('nft list table netdev orbo_bouygues_wan2'), '"eth3.100"') > 0);

	let log = filter(peer('/log'), (f) => f.vlan == 100), v4 = of(log, 'dhcp4'), v6 = of(log, 'dhcp6');

	all_pcp('DHCPv4, from the first packet', v4, 6, 100);
	all_pcp('DHCPv6, from the first packet', v6, 6, 100);
	all_pcp('router solicitations', of(log, 'rs'), 0, 100);
	check('every tagged frame has the MAC address of the Bbox', !length(filter(log, (f) => f.src != HEX)));

	for (let f in [filter(v4, (x) => x.type == 1)[0], filter(v4, (x) => x.type == 3)[0]]) {
		check(`DHCPv4 ${f?.type}: vendor class BYGTELIAD`, f?.options?.['60'] == hexenc('BYGTELIAD'), f?.options?.['60']);
		check(`DHCPv4 ${f?.type}: client identifier 01 + MAC`, f?.options?.['61'] == `01${HEX}`, f?.options?.['61']);
	}

	const s6 = filter(v6, (f) => f.type == 1)[0]?.options ?? {};

	check('SOLICIT: DUID 00030001 + MAC, a prefix and an address asked for', s6['1'] == `00030001${HEX}` && s6['25'] != null && s6['3'] != null, s6);

	/* ordinary traffic, some of it marked: as a program on the router could */
	sh('ip route add 198.51.100.0/24 via 89.0.0.1 dev eth3.100; ip rule add pref 1 to 198.51.100.0/24 lookup main; ip neigh flush dev eth3.100');
	peer('/clear');
	check('ping through the line', system('ping -c 2 -W 2 198.51.100.1 >/dev/null 2>&1') == 0);

	// `meta priority` first: nft cannot read it after `ip dscp set`.
	const mark = sh(`nft 'table inet orbo_test { chain o { type route hook output priority 0; ip daddr 198.51.100.2 meta priority set 0:6 ip dscp set 4; }; }'`);

	check('packets can be marked', !length(mark), mark);
	sh('ping -c 2 -W 2 198.51.100.2');
	log = peer('/log');
	all_pcp('ARP', of(log, 'arp'), 0, 100);
	all_pcp('ping', filter(log, (f) => f.dst == '198.51.100.1'), 0, 100);

	const marked = filter(log, (f) => f.dst == '198.51.100.2');

	all_pcp('marked ping', marked, 0, 100);
	check('its DSCP is left alone', marked[0]?.dscp == 4 && marked[0]?.ok, marked[0]);

	/* a renewal answered by another server: only the firewall's Allow-DHCP-Renew lets it in */
	peer('/mode/relay');
	peer('/clear');
	sh('ubus call network.interface.wan2 renew');

	const r = wait_until('a renewal', () => renewals()[0], 10);

	sleep(6000);
	check('unicast, with priority 6 and the same options', r?.renew == 'unicast' && r.pcp == 6 && r.options['60'] == hexenc('BYGTELIAD') && r.options['61'] == `01${HEX}`, r);
	check('its answer came through the firewall: asked once', length(renewals()) == 1 && iface('wan2')?.up, renewals());
	peer('/mode/ok');
	sh('nft delete table inet orbo_test; ip route del 198.51.100.0/24');

	/* 3. straight to SFR ──────────────────────────────────────────────── */

	peer('/line/sfr');
	peer('/clear');

	if (!change({ interface: 'wan2', proto: 'dhcp', sfr: {} }))
		return;

	const sfr = line_up('10.12.0.3', 31, '2001:db8:cc00::', 56);

	check('on the port itself', sfr?.l3_device == 'eth3', sfr?.l3_device);
	wait_until('the VLAN device of Bouygues is gone', () => !stat('/sys/class/net/eth3.100'), 30);
	wait_until('its priority rules are gone', () => index(tables(), 'orbo_bouygues') < 0, 30);

	log = peer('/log');
	v4 = filter(of(log, 'dhcp4'), (f) => f.vlan == null);
	v6 = filter(of(log, 'dhcp6'), (f) => f.vlan == null);

	const d = filter(v4, (f) => f.type == 1)[0]?.options ?? {}, s = filter(v6, (f) => f.type == 1)[0]?.options ?? {};

	all_pcp('DHCPv4', filter(v4, (f) => f.answered), null, null);
	check('vendor class', d['60'] == hexenc(V.SFR_VENDOR), d['60']);
	check('client identifier and DUID from the port\'s own address', d['61'] == `01${OWN}` && s['1'] == `00030001${OWN}`, [d['61'], s['1']]);
	check('no DHCPv6 vendor class', s['16'] == null, s);

	const route = filter(sfr?.route ?? [], (x) => x.target == '0.0.0.0')[0];

	check('default route through the other end of the /31', route?.nexthop == '10.12.0.2', sfr?.route);
	check('orbo.wan status: provider, /31 and gateway', uplink()?.provider == 'sfr' && uplink().ipv4?.mask == 31 && uplink().ipv4.gateway == '10.12.0.2', uplink());
	sh('ip route add 198.51.100.0/24 via 10.12.0.2 dev eth3');
	check('ping through the /31', system('ping -c 2 -W 2 198.51.100.1 >/dev/null 2>&1') == 0, sh('ip addr show eth3; ip route; ip neigh'));

	/* short leases: renewals make no noise */
	writefile(HOOK, `echo "$ACTION $INTERFACE \${IFUPDATE_ADDRESSES:+address}" >>${HOOK_LOG}\n`);
	unlink(HOOK_LOG);
	peer('/clear');

	const had = events();

	wait_until('two renewals of a 60 s lease', () => length(renewals()) >= 2, 100);
	sleep(3000);

	const seen = filter(split(readfile(HOOK_LOG) ?? '', '\n'), (l) => match(l, / wan2 /));

	check('netifd says nothing when a renewal changes nothing', !length(seen), seen);
	check('no event is recorded', events() == had, [had, events()]);

	/* the server does not answer unicast: the lease is kept by a broadcast */
	peer('/mode/deaf');
	peer('/clear');
	wait_until('a broadcast renewal', () => length(filter(renewals(), (f) => f.renew == 'broadcast')), 60);
	check('the line stayed up', iface('wan2')?.up && !match(readfile(HOOK_LOG) ?? '', /ifdown wan2 /), readfile(HOOK_LOG));

	/* no answer at all: the lease is lost, then comes back by itself */
	peer('/mode/silent');
	wait_until('the lease is lost', () => !length(iface('wan2')?.['ipv4-address']), 90);
	peer('/clear');
	sleep(20000);

	const tries = filter(of(peer('/log'), 'dhcp4'), (f) => f.type == 1);

	check('while it is lost: one DISCOVER every 3 s, no more', length(tries) >= 3 && length(tries) <= 8, length(tries));
	peer('/mode/ok');
	line_up('10.12.0.3', 31, '2001:db8:cc00::', 56);
	wait_until('the test\'s hook saw the line come back (control)', () => match(readfile(HOOK_LOG) ?? '', /ifup wan2 /), 10);

	/* with the MAC address and vendor class of the user's own box */
	peer('/clear');

	if (!change({ interface: 'wan2', proto: 'dhcp', sfr: { macaddr: MAC, vendorid: 'neufbox_test' } }))
		return;

	const own = wait_until('a DISCOVER with them', () => filter(of(peer('/log'), 'dhcp4'), (f) => f.answered && f.src == HEX && f.type == 1)[0], 60);

	check('box\'s own values', own?.options?.['60'] == hexenc('neufbox_test') && own?.options?.['61'] == `01${HEX}`, own);
	line_up('10.12.0.3', 31, '2001:db8:cc00::', 56);

	/* 4. off ──────────────────────────────────────────────────────────── */

	if (!change({ interface: 'wan2', proto: 'dhcp' }))
		return;

	wait_until('the port has its own MAC address again', () => replace(trim(readfile('/sys/class/net/eth3/address') ?? ''), /:/g, '') == OWN, 30);

	const c1 = cursor(), now = c1.get_all('network');
	const text = (x) => sprintf('%J', map(sort(filter(keys(x ?? {}), (k) => k != '.index')), (k) => [k, x[k]]));

	for (let name in keys({ ...now, ...plain.network }))
		check(`network.${name} is as before`, text(now[name]) == text(plain.network[name]), { before: plain.network[name], now: now[name] });

	check('orbo.provider_wan2 is gone', c1.get('orbo', 'provider_wan2') == null);
	check('the wan zone is as before', index(readfile('/etc/config/firewall'), 'wan26') < 0);
	check('no priority rules', index(tables(), 'orbo_') < 0, tables());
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
peer('/line/orange');
unlink(HOOK);
unlink(HOOK_LOG);
sh('nft delete table inet orbo_test; ip rule del pref 1; ip route del 198.51.100.0/24');

for (let c in CONFIGS)
	writefile(`/etc/config/${c}`, saved[c]);

sh('ubus call network reload; /etc/init.d/firewall reload; /usr/libexec/orbo-orange sync');
sleep(3000);
printf(failures ? '%d checks failed\n' : 'all checks passed\n', failures);
exit(failures ? 1 : 0);
