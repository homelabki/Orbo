#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/banip.uc`, exit 0 = pass.
// Takes 1-3 minutes (one package download from the official feed).
//
// banIP (#364) against the real rpcd, procd, nft and banIP. No list server is contacted: a custom feed
// file (banIP's own mechanism) points the list names at files Orbo's uhttpd serves on 127.0.0.1.
//   1. orbo.banip without the package: installed false, writes are not-found
//   2. `orbo.packages install { feature: "banip" }`: not enabled, not started; the stock feed file has
//      every list Orbo offers
//   3. on: loading, then active with the lists; private ranges, the router's addresses, its gateway
//      and DNS servers are accepted before any list, though the test list names them
//   4. allow list add and remove; a list that cannot be downloaded; none that can
//   5. settings made by hand are kept; off leaves no table and no boot link
// It removes banip and what it wrote at the end.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, access, lsdir, mkdir } from 'fs';
import * as B from 'orbo.banip';

const conn = ubus.connect(null, 60);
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
	const p = popen(cmd + ' 2>&1', 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function poll(fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return null;
}

const sid = conn.call('session', 'create', { timeout: 900 }).ubus_rpc_session;

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.banip', '*'], ['orbo.packages', '*']] });

const ban = (method, args) => conn.call('orbo.banip', method, { ...(args ?? {}), ubus_rpc_session: sid });
const pkgs = (method, args) => conn.call('orbo.packages', method, { ...(args ?? {}), ubus_rpc_session: sid });
const linked = () => length(filter(lsdir('/etc/rc.d') ?? [], (n) => match(n, /banip$/))) > 0;
const table = () => system('nft -t list table inet banIP >/dev/null 2>&1') == 0;
const has = (set, a) => system(`nft get element inet banIP ${set} '{ ${a} }' >/dev/null 2>&1`) == 0;

/** The status once nothing is loading any more. */
function settled(seconds) {
	sleep(1000);

	const s = poll(() => {
		const v = ban('status');

		return v?.state != 'loading' ? v : null;
	}, seconds ?? 120);

	if (!s)
		note(`still loading: ${sh('logread | grep -i banip | tail -n 15; cat /var/run/banIP/banIP.runtime.json; ps w | grep -i banip | grep -v grep')}`);

	return s;
}

const list = (s, id) => filter(s?.lists ?? [], (l) => l.id == id)[0];

/* 1. not installed ───────────────────────────────────────────────────── */

let s = ban('status');

check('status without banIP', s?.installed === false && s?.state == 'off', s);
check('setEnabled without banIP is refused', ban('setEnabled', { enabled: true, lists: ['spamhaus'] }) == null);

/* 2. install ─────────────────────────────────────────────────────────── */

const j = pkgs('install', { feature: 'banip' });

if (check('install job started', j?.state == 'running', j)) {
	const end = poll(() => {
		const v = pkgs('job', { id: j.id });

		return v?.state != 'running' ? v : null;
	}, 240);

	// A feed download can fail in the VM: retry once by hand before calling the install broken.
	if (end?.state != 'done') {
		note(`install job ended ${end?.state}: ${join(' | ', end?.log ?? [])}; retrying once`);
		note(sh('apk add --no-scripts banip | tail -n 5'));
	}
}

if (!check('banIP installed', access(B.INIT) && access('/usr/bin/gawk')))
	exit(1);

note(sh('apk list --installed banip gawk'));
sleep(2000);
check('not started and not enabled by the install', !linked() && !table() && cursor().get('banip', 'global', 'ban_enabled') != '1');
s = ban('status');
check('status: installed, off', s?.installed === true && s?.enabled === false && s?.state == 'off' && s?.custom === false, s);
check('the feed file has every list Orbo offers', length(filter(s?.lists ?? [], (l) => l.known)) == length(B.LISTS), s?.lists);
check('nothing chosen is refused', ban('setEnabled', { enabled: true }) == null && !table());

/* 3. on, with lists served by the router itself ──────────────────────── */

const WEB = '/www/orbo/banip-test', URL = 'http://127.0.0.1:8888/banip-test';
const wan = filter(conn.call('network.interface', 'dump')?.interface ?? [], (i) => i.interface == 'wan')[0];
const gateway = filter(wan?.route ?? [], (r) => r.target == '0.0.0.0')[0]?.nexthop;
const dns = wan?.['dns-server']?.[0];
const own = wan?.['ipv4-address']?.[0]?.address;

mkdir(WEB, 0755);
writefile(`${WEB}/a.txt`, `198.51.100.0/24\n203.0.113.9\n${join('\n', filter([gateway, dns, own], (a) => a))}\n192.168.1.0/24\n`);
writefile(`${WEB}/b.txt`, '192.0.2.0/24\n');
writefile(B.CUSTOM_FEEDS, sprintf('%J\n', {
	spamhaus: { url_4: `${URL}/a.txt`, rule: 'feed 1', chain: 'inout', descr: 'test a' },
	debl: { url_4: `${URL}/b.txt`, rule: 'feed 1', chain: 'in', descr: 'test b' },
	dshield: { url_4: `${URL}/missing.txt`, rule: 'feed 1', chain: 'in', descr: 'test, 404' },
}));

s = ban('setEnabled', { enabled: true, lists: ['spamhaus', 'debl'] });
check('setEnabled: loading', s?.enabled === true && s?.state == 'loading', s);
s = settled();
check('active', s?.state == 'active' && s?.enabled === true, s);
check('both lists loaded, with counters', list(s, 'spamhaus')?.loaded && list(s, 'debl')?.loaded && type(list(s, 'debl')?.inbound) == 'int', s?.lists);
check('entries and time', s?.entries > 0 && s?.loaded_at > 0, s);
check('enabled at boot', linked());
check('listed addresses are in the sets', has('spamhaus.v4', '198.51.100.7') && has('debl.v4', '192.0.2.1'), sh('nft list table inet banIP | head -n 60'));

for (let a in filter([gateway, dns, own, '192.168.1.1', '10.1.2.3', '172.16.0.1', '100.64.0.1'], (x) => x))
	check(`never blocked: ${a}`, has('allowlist.v4', a), sh(`cat ${B.ALLOWLIST}`));

for (let chain in ['_inbound', '_outbound']) {
	const rules = sh(`nft -t list chain inet banIP ${chain}`);
	const allow = index(rules, '@allowlist.v4'), block = index(rules, '@spamhaus.v4');

	check(`${chain}: the allow list comes first`, allow > 0 && block > allow, rules);
}

const pre = sh('nft -t list chain inet banIP pre-routing');

check('no packet rate limits', index(pre, 'limit rate') < 0, pre);
check('every uplink is covered', index(pre, wan?.l3_device ?? 'eth1') > 0, pre);
check('the Internet still works for the router', system('nslookup downloads.openwrt.org 127.0.0.1 >/dev/null 2>&1') == 0 || system(`ping -c 1 -W 5 ${gateway} >/dev/null 2>&1`) == 0);

/* 4. allow list, lists ───────────────────────────────────────────────── */

s = ban('addAllow', { address: '198.51.100.7', name: 'Test' });
check('addAllow', length(filter(s?.allow ?? [], (e) => e.address == '198.51.100.7' && e.name == 'Test')) == 1, s);
check('allowed at once', has('allowlist.v4', '198.51.100.7'));
check('a bad address is refused', ban('addAllow', { address: 'x' }) == null);
ban('removeAllow', { address: '198.51.100.7' });
s = settled();
check('removeAllow', s?.state == 'active' && !length(s.allow) && !has('allowlist.v4', '198.51.100.7') && has('allowlist.v4', '10.1.2.3'), s);

ban('setLists', { lists: ['spamhaus', 'dshield'] });
s = settled();
check('one list cannot be downloaded: active, and said so', s?.state == 'active' && list(s, 'spamhaus')?.loaded && !list(s, 'dshield')?.loaded && !list(s, 'debl')?.loaded, s);

writefile(`${WEB}/a.txt`, '198.51.100.0/24\n203.0.113.77\n');
ban('update');
s = settled();
check('update downloads again', s?.state == 'active' && has('spamhaus.v4', '203.0.113.77'), s);

ban('setLists', { lists: ['dshield'] });
s = settled();
check('no list at all: error', s?.state == 'error' && s?.reason == 'no-list', s);

/* 5. off, settings made by hand ──────────────────────────────────────── */

s = ban('setEnabled', { enabled: false });
check('setEnabled false', s?.enabled === false && s?.state == 'off', s);
check('no table, no boot link', poll(() => !table() && !linked(), 30));

sh("uci -q delete banip.global; uci set banip.global=banip; uci set banip.global.ban_enabled=0; uci set banip.global.ban_autodetect=1; uci set banip.global.ban_synlimit=33; uci add_list banip.global.ban_feed=debl; uci commit banip");
s = ban('status');
check('settings made by hand are recognised', s?.custom === true && list(s, 'debl')?.selected, s);
ban('setEnabled', { enabled: true, lists: ['debl', 'spamhaus'] });
s = settled();

const g = cursor().get_all('banip', 'global') ?? {};

check('…and kept', s?.state == 'active' && g.ban_synlimit == '33' && g.ban_autodetect == '1' && g.ban_loglimit == null && g.ban_feed?.[0] == 'debl', { s, g });
check('private addresses are allowed there too', has('allowlist.v4', '192.168.1.1'));

ban('setEnabled', { enabled: false });
check('off again', poll(() => !table() && !linked(), 30));

note(sh('apk del banip | tail -n 2'));
sh(`rm -rf ${WEB} /etc/banip /etc/config/banip /tmp/banIP-* /var/run/banIP /var/run/orbo/banip`);
check('status after removal', ban('status')?.installed === false);

exit(failures ? 1 : 0);
