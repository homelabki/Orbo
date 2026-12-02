#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed), exit 0 = pass. Captive portal sign-in (#185).
//
// The VM has no Wi-Fi: `network.wwan` is put on eth2 (a second QEMU user network, 10.0.3.0/24,
// see wan.uc) for the test. The check URL points at the harness's HTTP server (ORBO_TEST_HTTP),
// which answers like a portal or like the internet; 10.0.3.2 is the same host seen through eth2.
//   1. portalCheck: not connected, sign-in page, online, no answer (real sockets, device bound)
//   2. the sign-in access with a made-up MAC: ruleset, timeout, rules and route load, loading
//      again keeps the device, and a marked packet is routed through eth2
//   3. portalClose removes everything

import * as ubus from 'ubus';
import { popen, readfile, writefile } from 'fs';
import * as P from 'orbo.portal';

const conn = ubus.connect();
const MAC = '02:00:00:00:01:85';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(`( ${cmd} ) 2>&1`, 'r');
	const out = p.read('all');
	const rc = p.close();
	return { out, rc };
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

function portal(url) {
	sh(`uci set orbo.portal=portal; uci set orbo.portal.url='${url}'; uci commit orbo`);
	return conn.call('orbo.wan', 'portalCheck', {});
}

const port = match(getenv('ORBO_TEST_HTTP') ?? 'http://10.0.2.2:8080', /:([0-9]+)$/)[1];
const base = `http://10.0.3.2:${port}`;
const saved = { network: readfile('/etc/config/network'), orbo: readfile('/etc/config/orbo') };

/* 1. portalCheck ─────────────────────────────────────────────────────── */

let r = conn.call('orbo.wan', 'portalCheck', {});
check('no Wi-Fi uplink → not connected', r?.state == 'not-connected', r);
check('portalOpen without an uplink → refused', conn.call('orbo.wan', 'portalOpen', {}) == null);

sh('uci set network.wwan=interface; uci set network.wwan.proto=dhcp; uci set network.wwan.device=eth2; uci set network.wwan.metric=30; uci commit network; ubus call network reload');

const up = wait_until('wwan (eth2) up with a gateway', () => {
	const u = P.uplink(conn.call('network.interface', 'dump'));
	return u?.gateway ? u : null;
}, 60);

if (up) {
	check('uplink: eth2, its gateway and DNS', up.device == 'eth2' && up.gateway == '10.0.3.2' && length(up.dns) > 0, up);

	r = portal(`${base}/portal`);
	check('a redirect → sign-in page', r?.state == 'portal' && r?.url == `${base}/login?id=1`, r);

	r = portal(`${base}/generate_204`);
	check('204 → online', r?.state == 'online', r);

	r = portal('http://10.0.3.2:1/');
	check('nothing listening → offline', r?.state == 'offline' && r?.reason == 'no-answer', r);

	/* 2. access ──────────────────────────────────────────────────────── */

	writefile('/tmp/orbo-portal-test.nft', P.nft_ruleset(up.dns[0]));

	for (let i = 0; i < 2; i++) {
		for (let cmd in [P.route_command(up), 'nft -f /tmp/orbo-portal-test.nft', P.client_command(MAC)]) {
			r = sh(cmd);
			check(`runs (${i + 1}): ${substr(cmd, 0, 60)}`, r.rc == 0, r);
		}
	}

	// Loading the ruleset again (another device opens access) keeps this one.
	sh('nft -f /tmp/orbo-portal-test.nft');
	r = sh('nft list table inet orbo_portal').out;
	check('the device is in the set, with a timeout', index(r, MAC) > 0 && match(r, /expires/), r);
	check('each rule is there once', length(split(r, '@clients')) == 5, r);

	r = sh('ip -4 rule show').out;
	check('both rules, once', length(split(r, 'fwmark 0x1000000')) == 3, r);

	r = sh(`ip -4 route get 1.1.1.1 mark ${P.MARK}`).out;
	check('a marked packet leaves through eth2', index(r, 'dev eth2') > 0, r);

	r = sh('ip -4 route get 1.1.1.1').out;
	check('others do not', index(r, 'dev eth1') > 0, r);

	const lan = P.lan_address(conn.call('network.interface', 'dump'));

	r = sh(`ip -4 route get ${lan} mark ${P.MARK}`).out;
	check('the router itself stays reachable', index(r, 'local ') == 0, r);

	sh('/etc/init.d/firewall reload');
	check('a firewall reload keeps the access', index(sh('nft list table inet orbo_portal').out, MAC) > 0);

	/* 3. close ───────────────────────────────────────────────────────── */

	r = conn.call('orbo.wan', 'portalClose', {});
	check('portalClose', r?.closed, r);
	check('the table is gone', sh('nft list table inet orbo_portal').rc != 0);
	check('the rules are gone', index(sh('ip -4 rule show').out, 'fwmark 0x1000000') < 0);
	check('the route is gone', index(sh(`ip -4 route show table ${P.TABLE}`).out, 'default') < 0);
	check('portalClose again is fine', conn.call('orbo.wan', 'portalClose', {})?.closed);
}

/* restore ────────────────────────────────────────────────────────────── */

for (let c, text in saved)
	writefile(`/etc/config/${c}`, text);

sh('rm -f /tmp/orbo-portal-test.nft; ubus call network reload');
wait_until('wwan gone', () => conn.call('network.interface', 'status', { interface: 'wwan' }) == null, 30);
wait_until('lan up', () => conn.call('network.interface', 'status', { interface: 'lan' })?.up, 30);

printf('%d failure(s)\n', failures);
exit(failures ? 1 : 0);
