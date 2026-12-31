#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/dns.uc`, exit 0 = pass.
// DNS (#56) end to end, with no internet dependency: blocklists come from a uhttpd started here on
// 127.0.0.1:18080, and a second dnsmasq on 127.0.0.1:5399 answers every *.orbo-test.example name with
// 1.2.3.4, so NXDOMAIN can only come from Orbo's blocklist (real resolvers answer NXDOMAIN for
// example domains).
//   1. install: cron line, orbo.dns defaults, https-dns-proxy taken over (no instance, no dnsmasq
//      change, no redirect, no heartbeat), status over ubus
//   2. a list + filtering + allowlist + query log, staged through orbo.dns and applied with
//      orbo.apply; the cron job's update downloads and compiles; dnsmasq answers NXDOMAIN for a
//      listed domain, forwards the allowlisted one; the query log and counters see it
//   3. a failed download and a too-large list keep the previous list
//   4. a group (parental controls hook) compiles its own servers-file
//   5. DoH staged (not applied: that would need the internet), then everything turned off again

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, mkdir, unlink, stat, access } from 'fs';

const conn = ubus.connect();
const DIR = '/tmp/orbo/dns';
const WWW = '/tmp/orbo-dns-www';
const PORT = 18080;
const BASE = `http://127.0.0.1:${PORT}`;
const JOB = '/usr/libexec/orbo-dns';
const TEST_DNS = '127.0.0.1#5399';
const TEST_DOMAIN = 'orbo-test.example';
// A public address: dnsmasq's rebind protection refuses private and documentation ranges.
const TEST_IP = '1.2.3.4';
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
	return out;
}

function session() {
	const sid = conn.call('session', 'create', { timeout: 600 }).ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'https-dns-proxy', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.dns', '*'], ['orbo.wizard', '*']] });
	return sid;
}

const dns = (sid, method, args) => conn.call('orbo.dns', method, { ...(args ?? {}), ubus_rpc_session: sid });
const apply = (sid, method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });

function get(config, section, option) {
	return cursor().get(config, section, option);
}

function dnsmasq_section() {
	let name = null;

	cursor().foreach('dhcp', 'dnsmasq', (s) => { name ??= s['.name']; });
	return name;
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

/** Stage through orbo.dns, apply with rollback, keep. */
function commit_change(sid, what, method, args) {
	const s = dns(sid, method, args);

	if (!check(`${what}: staged`, s?.state == 'staged', s))
		return false;

	const a = apply(sid, 'apply', { timeout: 60 });

	check(`${what}: confirming`, a?.state == 'confirming', a);
	sleep(3000);

	const k = apply(sid, 'keep');

	return check(`${what}: kept`, k?.state == 'idle' && k?.last?.outcome == 'kept', k);
}

/** One update run of the cron job, after any run cron started has finished. */
function update() {
	wait_until('no update running', () => !access(`${DIR}/ulock`), 120);
	sh(`${JOB} update 2>&1`);
}

let dnsmasq_traced = false;

/**
 * nslookup through dnsmasq. dnsmasq restarts after each DNS change: wait (up to 20 s) until it
 * answers; if it never does, print once what procd and dnsmasq logged, to tell a crash from a slow start.
 */
function lookup(name) {
	let out;

	for (let i = 0; i < 20; i++) {
		out = sh(`nslookup ${name} 127.0.0.1 2>&1`);

		if (!match(out, /Connection refused|no servers could be reached/))
			return out;

		sleep(1000);
	}

	if (!dnsmasq_traced) {
		dnsmasq_traced = true;
		printf('    --- dnsmasq not answering: pidof [%s]\n%s\n', trim(sh('pidof dnsmasq')),
			sh("(ubus call service list '{\"name\":\"dnsmasq\"}'; uci -q show dhcp | grep -E 'serversfile|logfacility|logqueries'; " +
				"ls -la /tmp/dnsmasq.*.d/ /tmp/orbo-dns-query.log; " +
				"logread | grep -E 'dnsmasq|jail|procd' | grep -vE 'using only locally|read /|reading /|using nameserver' | tail -n 50) 2>&1"));
	}

	return out;
}

/**
 * lookup() until NXDOMAIN is (`blocked`) or is not in the answer, up to `seconds`: dnsmasq rereads
 * its servers-file on a reload, which takes several seconds on a slow VM. Returns the last answer.
 */
function lookup_until(name, blocked, seconds) {
	let out;

	for (let i = 0; i < (seconds ?? 30); i++) {
		out = lookup(name);

		if ((index(out, 'NXDOMAIN') >= 0) == blocked)
			break;

		sleep(1000);
	}

	return out;
}

function metas() {
	return json(readfile(`${DIR}/lists.json`) ?? '{}');
}

/* 1. install ──────────────────────────────────────────────────────────── */

const sec = dnsmasq_section();
const tab = readfile('/etc/crontabs/root') ?? '';

check('job installed', access(JOB, 'x'));
check('exactly one cron line', length(filter(split(tab, '\n'), (l) => index(l, '/usr/libexec/orbo-dns tick') >= 0)) == 1, tab);
check('orbo.dns exists, filtering off', get('orbo', 'dns') == 'dns' && get('orbo', 'dns', 'filtering') == '0');
check('update time is spread out', match(get('orbo', 'dns', 'update_at') ?? '', /^0[345]:[0-5][0-9]$/) != null, get('orbo', 'dns', 'update_at'));
check('https-dns-proxy is installed (router packages, #403)', access('/etc/init.d/https-dns-proxy', 'x'));
check('https-dns-proxy does not edit dnsmasq', get('https-dns-proxy', 'config', 'dnsmasq_config_update') == '-');
check('https-dns-proxy does not redirect DNS', get('https-dns-proxy', 'config', 'force_dns') == '0');
check('https-dns-proxy has no heartbeat', get('https-dns-proxy', 'config', 'heartbeat_domain') == '-');

let instances = 0;

cursor().foreach('https-dns-proxy', 'https-dns-proxy', () => { instances++; });
check('no DoH instance until DoH is turned on', instances == 0, instances);
check('dnsmasq not pointed at the proxy', index(sprintf('%J', get('dhcp', sec, 'server') ?? []), '#505') < 0, get('dhcp', sec, 'server'));
check('no https-dns-proxy backup left in dhcp', get('dhcp', sec, 'doh_backup_server') == null && get('dhcp', sec, 'doh_backup_noresolv') == null);
check('no serversfile, no query log', get('dhcp', sec, 'serversfile') == null && get('dhcp', sec, 'logfacility') == null);

let st = conn.call('orbo.dns', 'status', {});

check('status answers', st?.filtering === false && st?.cron === true && st?.upstream?.doh_available === true, st);
check('status: dnsmasq metrics are read', st?.stats?.source == 'dnsmasq', st?.stats);
check('status: no list, nothing downloaded', length(st?.lists ?? [1]) == 0 && length(keys(metas())) == 0, st?.lists);

/* 2. a list, filtering, allowlist, query log ──────────────────────────── */

// The test upstream for *.orbo-test.example (removed at the end).
sh('dnsmasq -C /dev/null --port=5399 --listen-address=127.0.0.1 --bind-interfaces --no-resolv --no-hosts ' +
	`--address=/${TEST_DOMAIN}/${TEST_IP} --pid-file=/tmp/orbo-test-dns.pid --user=root --group=root 2>&1`);
sh(`uci add_list dhcp.${sec}.server='/${TEST_DOMAIN}/${TEST_DNS}' && uci commit dhcp && /etc/init.d/dnsmasq reload 2>&1`);
sleep(2000);
check('test upstream answers through dnsmasq', index(lookup(`ads.${TEST_DOMAIN}`), TEST_IP) >= 0, lookup(`ads.${TEST_DOMAIN}`));

mkdir(WWW, 0755);
writefile(`${WWW}/list1.txt`, join('\n', [
	'# Orbo test list (hosts format)',
	'0.0.0.0 blocked.orbo-test.example',
	'0.0.0.0 ads.orbo-test.example',
	'0.0.0.0 shop.orbo-test.example',
	'127.0.0.1 localhost',
	'',
]));
writefile(`${WWW}/list2.txt`, '||tracker.orbo-test.example^\nkids.orbo-test.example\n');
sh(`uhttpd -p 127.0.0.1:${PORT} -h ${WWW} 2>&1`);
wait_until('test HTTP server answers', () => index(sh(`uclient-fetch -q -O - ${BASE}/list1.txt 2>/dev/null`), 'blocked.orbo-test.example') >= 0, 10);

const A = session();

check('invalid list URL refused, nothing staged', dns(A, 'setLists', { lists: [{ name: 'x', url: "http://x/'; reboot" }] }) == null
	&& apply(A, 'status')?.state == 'idle');

commit_change(A, 'list', 'setLists', { lists: [
	{ name: 'Test list', url: `${BASE}/list1.txt`, enabled: true },
	{ name: 'Kids list', url: `${BASE}/list2.txt`, enabled: false },
] });

const lists = conn.call('orbo.dns', 'status', {})?.lists ?? [];
const L1 = lists[0]?.id, L2 = lists[1]?.id;

check('two lists, the second off', L1 == 'dnsl_test_list' && L2 == 'dnsl_kids_list' && lists[1]?.status == 'off', lists);

commit_change(A, 'filtering', 'setFiltering', { enabled: true, allow: ['shop.orbo-test.example'], query_log: true });

const servers = `/tmp/dnsmasq.${sec}.d/.orbo-blocklist.servers`;

check('dnsmasq reads Orbo\'s servers-file', get('dhcp', sec, 'serversfile') == servers, get('dhcp', sec, 'serversfile'));
check('query log on', get('dhcp', sec, 'logqueries') == '1' && get('dhcp', sec, 'logfacility') == '/tmp/orbo-dns-query.log');
sleep(3000);	// dnsmasq restarts with the servers-file option

update();

let m = metas();

check('list downloaded', m[L1]?.status == 'ok' && m[L1]?.domains == 3, m);
check('disabled list not downloaded', m[L2] == null, m);
check('compiled servers-file', index(readfile(servers) ?? '', 'server=/blocked.orbo-test.example/\n') >= 0, readfile(servers));
check('allowlisted domain is forwarded, not blocked', index(readfile(servers) ?? '', 'server=/shop.orbo-test.example/#') >= 0
	&& index(readfile(servers) ?? '', 'server=/shop.orbo-test.example/\n') < 0);

let out = lookup_until('blocked.orbo-test.example', true);

if (!check('listed domain → NXDOMAIN', index(out, 'NXDOMAIN') >= 0, out))
	printf('    --- servers-file and dnsmasq\n%s\n', sh(`(head -n 5 ${servers}; ps w | grep '[d]nsmasq'; ` +
		`logread | grep -E 'dnsmasq|jail' | grep -vE 'using only locally|read /|reading /|using nameserver' | tail -n 30; ` +
		`ubus call service signal '{"name":"dnsmasq","signal":1}'; sleep 1; nslookup blocked.${TEST_DOMAIN} 127.0.0.1) 2>&1`));
// The allowlisted name goes to the default upstream (`#`), not the test one: only the log tells.
lookup('shop.orbo-test.example');

const raw_log = sh('tail -n 30 /tmp/orbo-dns-query.log 2>&1');

st = conn.call('orbo.dns', 'status', {});
check('status: filtering on, domains compiled', st?.filtering === true && st?.domains == 2 && st?.query_log === true, st);

// The cron job reads the query log on its next tick.
wait_until('no tick running', () => !access(`${DIR}/lock`), 60);
sh(`${JOB} tick 2>&1`);

const log = dns(A, 'log', { limit: 50 });
const entry = (d) => filter(log?.entries ?? [], (e) => e.domain == d)[0];

check('log: blocked lookup', entry('blocked.orbo-test.example')?.result == 'blocked', { log, raw_log });
check('log: allowlisted lookup not blocked', entry('shop.orbo-test.example') != null && entry('shop.orbo-test.example').result != 'blocked',
	{ log, file: sh('tail -n 20 /tmp/orbo-dns-query.log') });
check('log: top blocked', log?.top_blocked?.[0]?.domain == 'blocked.orbo-test.example', log?.top_blocked);
check('query log file truncated after reading', (stat('/tmp/orbo-dns-query.log')?.size ?? 0) < 4096);

// statistics (#294): the same tick fed the 7-day statistics (RAM only).
const ins = dns(A, 'stats', { range: '24h' });
const busiest = ins?.top_clients?.[0]?.client;

check('stats: lookups and blocked over 24 h, top blocked, busiest device', ins?.enabled === true && ins?.lookups >= 2 &&
	ins?.blocked >= 1 && ins?.top_blocked?.[0]?.domain == 'blocked.orbo-test.example' && busiest != null &&
	length(ins?.buckets) == 24, { ins, file: readfile(`${DIR}/insights.json`) });
check('stats: one device', dns(A, 'stats', { range: '7d', client: busiest })?.device?.lookups >= 1);
check('stats: bad range refused', dns(A, 'stats', { range: '1y' })?.buckets == null);

st = conn.call('orbo.dns', 'status', {});
check('counters: queries and blocked today', st?.stats?.queries >= 2 && st?.stats?.blocked >= 1,
	{ stats: st?.stats, metrics: conn.call('dnsmasq', 'metrics'), state: readfile(`${DIR}/stats.json`),
	  files: sh(`ls -la ${DIR} 2>&1`), dnsmasq: sh("ps w | grep '[d]nsmasq'") });

/* 3. failures keep the previous list ──────────────────────────────────── */

unlink(`${WWW}/list1.txt`);
writefile(`${DIR}/request`, '1\n');
update();
m = metas();
check('failed download: error recorded', m[L1]?.status == 'error' && m[L1]?.error == 'download-failed', m);
check('failed download: previous list kept', m[L1]?.domains == 3 && index(lookup_until('ads.orbo-test.example', true), 'NXDOMAIN') >= 0, m);

let big = '';

for (let i = 0; i < 200; i++)
	big += `0.0.0.0 host${i}.big.orbo-test.example\n`;

writefile(`${WWW}/list1.txt`, big);
sh("uci set orbo.dns.max_list_bytes='1024' && uci commit orbo");
update();
m = metas();
check('too-large list refused, previous kept', m[L1]?.error == 'too-large' && m[L1]?.domains == 3, m);
sh("uci set orbo.dns.max_list_bytes='20971520' && uci commit orbo");
update();
m = metas();
check('then accepted under the normal cap', m[L1]?.status == 'ok' && m[L1]?.domains == 200, m);
check('and blocking follows the new list', index(lookup_until('host7.big.orbo-test.example', true), 'NXDOMAIN') >= 0
	&& index(lookup_until('ads.orbo-test.example', false), 'NXDOMAIN') < 0);

/* 4. group (parental controls hook) ─────────────────────────────────── */

commit_change(A, 'group', 'setGroup', { tag: 'kids', lists: [L2] });
update();
m = metas();
check('group list downloaded although disabled globally', m[L2]?.status == 'ok' && m[L2]?.domains == 2, m);
check('group servers-file compiled', index(readfile(`${DIR}/groups/kids.servers`) ?? '', 'server=/tracker.orbo-test.example/') >= 0,
	readfile(`${DIR}/groups/kids.servers`));
// #142: a dnsmasq instance reads the group file as user dnsmasq: every directory on the way is
// 0755 and the file 0644, like the global blocklist.
for (let d in ['/tmp/orbo', DIR, `${DIR}/groups`])
	check(`${d} is 0755`, ((stat(d)?.mode ?? 0) & 0777) == 0755, sprintf('%o', (stat(d)?.mode ?? 0) & 0777));
check('group servers-file is 0644', ((stat(`${DIR}/groups/kids.servers`)?.mode ?? 0) & 0777) == 0644,
	sprintf('%o', (stat(`${DIR}/groups/kids.servers`)?.mode ?? 0) & 0777));
check('global filtering unaffected by the group', index(lookup('kids.orbo-test.example'), 'NXDOMAIN') < 0);
commit_change(A, 'group removed', 'setGroup', { tag: 'kids', lists: [] });
update();
check('group file removed', !access(`${DIR}/groups/kids.servers`));

/* 5. DoH staged only; then everything off ───────────────────────────── */

let s = dns(A, 'setUpstream', { mode: 'encrypted', doh: [{ id: 'quad9' }, { id: 'cloudflare' }] });

check('DoH staged', s?.state == 'staged', s);

const diff = apply(A, 'diff')?.changes ?? [];

check('DoH change set touches dhcp and https-dns-proxy, labelled DNS',
	length(filter(diff, (c) => c.config == 'https-dns-proxy' && c.section == 'orbo_doh1' && c.label == 'DNS')) > 0
	&& length(filter(diff, (c) => c.config == 'dhcp' && c.option == 'server')) > 0, diff);
check('session view reads encrypted', dns(A, 'status')?.upstream?.mode == 'encrypted');
apply(A, 'discard');
check('discarded', apply(A, 'status')?.state == 'idle');

const wz = conn.call('orbo.wizard', 'status', { ubus_rpc_session: A });

check('wizard: DoH available', wz == null || wz?.doh !== false, wz);

commit_change(A, 'filtering off', 'setFiltering', { enabled: false, query_log: false });
check('serversfile and query log options removed', get('dhcp', sec, 'serversfile') == null && get('dhcp', sec, 'logfacility') == null);
update();
check('compiled file and downloaded lists dropped', !access(servers) && !access(`${DIR}/lists/${L1}.txt`));
wait_until('no tick running', () => !access(`${DIR}/lock`), 60);
sh(`${JOB} tick 2>&1`);
check('query log off: statistics erased (#294)', !access(`${DIR}/insights.json`) && dns(A, 'stats', {})?.enabled === false);
commit_change(A, 'lists removed', 'setLists', { lists: [] });

sh(`kill $(pgrep -f 'uhttpd -p 127.0.0.1:${PORT}') 2>/dev/null; rm -f ${WWW}/*; rmdir ${WWW}`);
sh(`uci del_list dhcp.${sec}.server='/${TEST_DOMAIN}/${TEST_DNS}' && uci commit dhcp && /etc/init.d/dnsmasq reload; ` +
	'kill $(cat /tmp/orbo-test-dns.pid) 2>/dev/null; rm -f /tmp/orbo-test-dns.pid');
conn.call('session', 'destroy', { ubus_rpc_session: A });

/* 9. the stock https-dns-proxy, started twice before Orbo takes it over (#403). Its second start (an interface that
 * comes up reloads it) saves its own proxies as "the servers from before", so its stop points dnsmasq at them again. */

const OWN = '/usr/libexec/orbo-packages', INIT = '/etc/init.d/https-dns-proxy';
const before = get('dhcp', sec, 'server');

sh(`uci set https-dns-proxy.config.dnsmasq_config_update='*'; for u in https://cloudflare-dns.com/dns-query https://dns.google/dns-query; do
	s=$(uci add https-dns-proxy https-dns-proxy); uci set https-dns-proxy.$s.resolver_url=$u; done; uci commit https-dns-proxy; ${INIT} start; ${INIT} start`);
check('stock proxy, started twice: dnsmasq points at it', index(sprintf('%J', get('dhcp', sec, 'server') ?? []), '127.0.0.1#5053') >= 0, get('dhcp', sec, 'server'));
// As at the end of Orbo's own install job: nobody turned DNS over HTTPS on.
const JOB_DIR = `/tmp/orbo/packages/jobs/j${time() + 1000}`;

sh(`mkdir -p ${JOB_DIR}`);
writefile(`${JOB_DIR}/meta.json`, sprintf('%J', { id: 'j1', action: 'install', packages: ['https-dns-proxy'], started: time() }));
sh(`${OWN} adopt; rm -f ${JOB_DIR}/meta.json; rmdir ${JOB_DIR}`);
check('taken over: dnsmasq has the servers it had', sprintf('%J', get('dhcp', sec, 'server')) == sprintf('%J', before), [before, get('dhcp', sec, 'server')]);
check('taken over: nothing of the stock proxy left in dhcp', !length(filter(['noresolv', 'doh_server', 'doh_backup_server', 'doh_backup_noresolv'], (o) => get('dhcp', sec, o) != null)));
instances = 0;
cursor().foreach('https-dns-proxy', 'https-dns-proxy', () => { instances++; });
check('taken over: no DoH instance', instances == 0, instances);

// An owner who used https-dns-proxy before Orbo keeps encrypted DNS, their providers and their redirect.
sh(`uci set https-dns-proxy.config.dnsmasq_config_update='*'; uci set https-dns-proxy.config.force_dns=1
	s=$(uci add https-dns-proxy https-dns-proxy); uci set https-dns-proxy.$s.resolver_url=https://dns.google/dns-query; uci set https-dns-proxy.$s.listen_port=5055
	uci commit https-dns-proxy; ${INIT} start`);
check('own setup on port 5055: dnsmasq points at it', index(sprintf('%J', get('dhcp', sec, 'server') ?? []), '127.0.0.1#5055') >= 0, get('dhcp', sec, 'server'));

for (let n in ['Orbo installed', 'Orbo upgraded']) {
	sh(`${OWN} doh`);
	instances = 0;
	cursor().foreach('https-dns-proxy', 'https-dns-proxy', () => { instances++; });
	check(`${n}: encrypted DNS of the owner stays on`, index(sprintf('%J', get('dhcp', sec, 'server') ?? []), '127.0.0.1#5055') >= 0 && get('dhcp', sec, 'noresolv') == '1' && instances == 1, [get('dhcp', sec, 'server'), instances]);
	// procd starts it on its own time after a restart: a look at once can come too early.
	check(`${n}: the proxy runs`, wait_until(`${n}: proxy started`, () => index(sh('ps w'), '-p 5055') >= 0, 10), sh('ps w | grep https-dns; logread | grep https-dns-proxy | tail -n 20'));
	check(`${n}: their redirect stays, the package no longer edits dnsmasq`, get('https-dns-proxy', 'config', 'force_dns') == '1' && get('https-dns-proxy', 'config', 'dnsmasq_config_update') == '-' && get('dhcp', sec, 'doh_server') == null);
}

sh(`uci -q delete dhcp.${sec}.server; uci -q delete dhcp.${sec}.noresolv`);
for (let x in type(before) == 'array' ? before : [])
	sh(`uci add_list dhcp.${sec}.server='${x}'`);
sh(`uci commit dhcp; ${OWN} doh; /etc/init.d/dnsmasq restart`);
check('off again: no instance, no redirect', get('https-dns-proxy', 'config', 'force_dns') == '0' && index(sh('ps w'), '-p 5055') < 0);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
