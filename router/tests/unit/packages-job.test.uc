// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Router packages (#403): mwan3, sqm-scripts, wireguard-tools and https-dns-proxy are optional. The rules
// (router/lib/orbo/packages.uc) and the one-shot script (router/libexec/orbo-packages) against a fake apk:
// which role gets them, what an upgrade from 1.7 keeps, waiting for Internet, retries, DNS meanwhile.

'use strict';

import { test, eq, ok, done } from 't';
import * as P from 'orbo.packages';

const T0 = 1798700000;
const WANT = '/etc/orbo/packages.json', LAST = '/tmp/orbo/packages/wanted.json';
const ROUTE = 'Iface\tDestination\tGateway\tFlags\neth1\t00000000\t0202000A\t0003\n';

const pkg = (name, deps, provides) => `P:${name}\nV:1-r1\nI:1000\n${deps ? `D:${deps}\n` : ''}${provides ? `p:${provides}\n` : ''}\n`;

/** Orbo 1.7, as installed: the four packages are its dependencies. */
const DB17 = pkg('base-files') + pkg('uhttpd') + pkg('orbo', 'uhttpd mwan3 sqm-scripts wireguard-tools https-dns-proxy')
	+ pkg('mwan3', 'ip-tiny so:libipset.so') + pkg('libipset13', null, 'so:libipset.so=13') + pkg('ip-tiny')
	+ pkg('sqm-scripts', 'kmod-sched') + pkg('kmod-sched') + pkg('wireguard-tools') + pkg('https-dns-proxy');
const DB18 = pkg('base-files') + pkg('uhttpd') + pkg('orbo', 'uhttpd');

const sec = (type_, o) => ({ '.type': type_, ...o });

function conf(extra) {
	const c = {
		network: { lan: sec('interface', { proto: 'static', ipaddr: '192.168.1.1/24' }), wan: sec('interface', { proto: 'dhcp' }) },
		dhcp: { cfg01: sec('dnsmasq', {}) },
		orbo: { main: sec('orbo', { configured: '1' }), dns: sec('dns', {}) },
		...(extra ?? {}),
	};

	for (let config, all in c)
		for (let name, s in all)
			s['.name'] = name;

	return c;
}

const DOH = { dhcp: { cfg01: sec('dnsmasq', { noresolv: '1', server: ['127.0.0.1#5053', '127.0.0.1#5054'] }) } };

function setup(db, cfg, files) {
	global.FAKE = {
		wall: T0, now: 100, dirs: {}, lsdirs: true, links: {}, system: [], cmds: [],
		files: { '/lib/apk/db/installed': db, '/etc/apk/world': 'base-files\norbo\n', '/proc/net/route': ROUTE, ...(files ?? {}) },
		listings: { '/var/cache/apk': ['APKINDEX.1a73ee28.tar.gz'] },
		uciconf: cfg,
		sim: null,
	};
	global.FAKE.files['/var/cache/apk/APKINDEX.1a73ee28.tar.gz'] = 'x';
	global.FAKE.popen = (cmd) => {
		if (index(cmd, 'df -k') == 0)
			return { out: 'Filesystem 1K-blocks Used Available Use% Mounted on\noverlay 32768 10000 20000 31% /overlay\n', rc: 0 };

		if (index(cmd, '--simulate') > 0)
			return global.FAKE.sim ?? { out: '(1/1) Installing mwan3 (1-r1)\nAfter this operation, 900 KiB of additional disk space will be used.\n', rc: 0 };

		if (index(cmd, 'apk fetch') > 0)
			return { out: '', rc: global.FAKE.fetch_rc ?? 0 };

		if (index(cmd, 'nslookup') == 0)
			return { out: '', rc: global.FAKE.dns_rc ?? 0 };

		if (index(cmd, 'get_proto_handlers') > 0)
			return { out: '', rc: 0 };

		return { out: '', rc: 0 };
	};
}

global.time = () => global.FAKE.wall;
global.clock = (m) => [global.FAKE.now, 0];
global.sleep = (ms) => true;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };
global.print = (s) => { global.FAKE.printed = (global.FAKE.printed ?? '') + s; };
global.ORBO_PACKAGES_TEST = true;

setup(DB18, conf());

const run = loadfile(sourcepath(0, true) + '/../../libexec/orbo-packages')();
const read = (path) => json(global.FAKE.files[path] ?? 'null');
const ran = (what) => length(filter(global.FAKE.system, (c) => index(c, what) >= 0));
const cron = () => index(global.FAKE.files['/etc/crontabs/root'] ?? '', 'orbo-packages tick') >= 0;
const want = (ids) => { global.FAKE.files[WANT] = sprintf('%J', { features: ids, reason: 'setup', at: T0 }); };

/* ── rules ───────────────────────────────────────────────────────────── */

test('role: only a device that routes is a router', () => {
	ok(P.is_router(conf()));
	ok(P.is_router(conf({ orbo: { mesh: sec('mesh', { role: 'main' }) } })), 'main mesh router');

	for (let role in ['ap', 'satellite', 'switch', 'whatever'])
		ok(!P.is_router(conf({ orbo: { mesh: sec('mesh', { role }) } })), role);

	ok(!P.is_router(conf({ network: { relay: sec('interface', { proto: 'relay' }) } })), 'bridge mode');
});

test('in use: what the configuration needs, not what the stock files contain', () => {
	const mw = (on) => ({
		wan: sec('interface', { enabled: '1' }), wan2: sec('interface', { enabled: on }),
		wan_m1_w1: sec('member', { interface: 'wan' }), wan2_m2_w1: sec('member', { interface: 'wan2' }),
		failover: sec('policy', { use_member: ['wan_m1_w1', 'wan2_m2_w1'] }), default_rule_v4: sec('rule', { use_policy: 'failover' }),
	});
	const net = { wan: sec('interface', { proto: 'dhcp' }), wan2: sec('interface', { proto: 'dhcp' }) };

	eq(P.features_in_use(conf()), []);
	eq(P.features_in_use(conf({ network: net, mwan3: mw('1') })), ['mwan3']);
	eq(P.features_in_use(conf({ network: net, mwan3: mw('0') })), [], 'one line on');
	eq(P.features_in_use(conf({ sqm: { eth1: sec('queue', { enabled: '0' }) } })), []);
	eq(P.features_in_use(conf({ ...DOH, sqm: { eth1: sec('queue', { enabled: '1' }) }, network: { wg0: sec('interface', { proto: 'wireguard' }) } })), ['sqm', 'wireguard', 'doh']);
});

test('upgrade from 1.7: a router keeps the four, another role what it uses, and only orphans', () => {
	const db = P.parse_installed(DB17), ap = { orbo: { mesh: sec('mesh', { role: 'ap' }) } };

	eq(P.orphans_of_upgrade(conf(), db, ['orbo']), ['mwan3', 'sqm', 'wireguard', 'doh']);
	eq(P.orphans_of_upgrade(conf(), db, ['orbo', 'mwan3']), ['sqm', 'wireguard', 'doh'], 'asked for by the user: apk keeps it');
	eq(P.orphans_of_upgrade(conf(ap), db, ['orbo']), []);
	eq(P.orphans_of_upgrade(conf({ ...ap, network: { wg0: sec('interface', { proto: 'wireguard' }) } }), db, ['orbo']), ['wireguard']);
	eq(P.orphans_of_upgrade(conf(), P.parse_installed(DB18), ['orbo']), [], 'from 1.8 on: nothing to do');
	eq(P.only_for(db, ['base-files', 'orbo', 'ip-tiny'], ['mwan3', 'sqm-scripts']), ['kmod-sched', 'libipset13', 'mwan3', 'sqm-scripts'], 'with their own dependencies, less what stays');
});

test('retries: a minute, doubled up to an hour', () => {
	eq(map([1, 2, 3, 6, 7, 50], P.retry_after), [60, 120, 240, 1920, 3600, 3600]);
});

test('view for the UI', () => {
	const w = { features: ['sqm'], reason: 'setup', at: T0 };

	eq(P.want_view(null, null, null), { features: [], state: 'none' });
	eq(P.want_view(w, null, null).state, 'waiting');
	eq(P.want_view(w, { why: 'offline' }, null).state, 'offline');
	eq(P.want_view(w, { why: 'no-space', message: 'needs 9 KiB', next: 5 }, null), { features: ['sqm'], reason: 'setup', state: 'failed', error: 'no-space', message: 'needs 9 KiB', retry_at: 5 });
	eq(P.want_view(w, { why: 'install' }, { id: 'j1', state: 'running' }).state, 'installing');
	eq(P.want_of({ features: ['nope'] }), null);
});

/* ── tick ────────────────────────────────────────────────────────────── */

test('tick: nothing wanted removes the cron line', () => {
	setup(DB18, conf(), { '/etc/crontabs/root': '0 1 * * * x\n* * * * * /usr/libexec/orbo-packages tick\n' });
	run.main('tick');
	eq(global.FAKE.files['/etc/crontabs/root'], '0 1 * * * x\n');
	eq(ran('apk'), 0);
});

test('tick: offline waits, written once; online installs in one job', () => {
	setup(DB18, conf(), { '/proc/net/route': 'Iface\tDestination\n' });
	want(['mwan3', 'sqm']);
	run.main('tick');
	eq(read(LAST), { why: 'offline' });
	eq(ran('apk'), 0);

	global.FAKE.files['/proc/net/route'] = ROUTE;
	run.main('tick');
	eq(ran("add '\\''mwan3'\\'' '\\''sqm-scripts'\\'' && { /usr/libexec/orbo-packages adopt"), 1, global.FAKE.system);
	ok(match(read(LAST).job, /^j[0-9]+$/));
	ok(!global.FAKE.dirs['/tmp/orbo/packages/want.lock'], 'lock released');
});

test('TV box port (#425): a change just kept that needs igmpproxy installs it', () => {
	const tv = { network: { orbo_tv_up: sec('interface', { proto: 'static' }) } };

	setup(DB18, conf(tv));
	run.main('reconcile', 'now');
	ok('igmpproxy' in read(WANT).features);
	eq(ran("'\\''igmpproxy'\\''"), 1);

	setup(DB18, conf());
	run.main('reconcile', 'now');
	ok(!('igmpproxy' in (read(WANT)?.features ?? [])));
});

test('tick: not while a change waits for Keep', () => {
	setup(DB18, conf(), { '/var/run/orbo/apply.json': '{"state":"confirming","deadline":150}' });
	want(['sqm']);
	run.main('tick', 'now');
	eq(ran('apk'), 0);
	global.FAKE.now = 500;	// rpcd's timer is long gone
	run.main('tick', 'now');
	eq(ran('sqm-scripts'), 1);
});

test('tick: too big for the flash, or not in the feeds: said, and tried again later', () => {
	setup(DB18, conf());
	want(['mwan3']);
	global.FAKE.sim = { out: '(1/1) Installing mwan3 (1-r1)\nAfter this operation, 40 MiB of additional disk space will be used.\n', rc: 0 };
	run.main('tick');
	eq([read(LAST).why, read(LAST).tries, read(LAST).next], ['no-space', 1, T0 + 60]);
	eq(ran('--progress-fd'), 0);

	global.FAKE.wall = T0 + 30;
	global.FAKE.sim = { out: 'ERROR: unable to select packages:\n  mwan3 (no such package)\n', rc: 1 };
	run.main('tick');
	eq(read(LAST).why, 'no-space', 'before its time: nothing');
	global.FAKE.wall = T0 + 61;
	run.main('tick');
	eq([read(LAST).why, read(LAST).tries], ['not-found', 1]);
	global.FAKE.wall = T0 + 130;
	run.main('tick');
	eq([read(LAST).tries, read(LAST).next], [2, T0 + 130 + 120]);
});

test('tick: a failed install is retried with a delay', () => {
	setup(DB18, conf());
	want(['sqm']);
	run.main('tick');

	const id = read(LAST).job;

	global.FAKE.files[`/tmp/orbo/packages/jobs/${id}/rc`] = '1\n';
	global.FAKE.files[`/tmp/orbo/packages/jobs/${id}/log`] = 'ERROR: sqm-scripts: network error\n';
	global.FAKE.wall = T0 + 60;
	run.main('tick');
	eq([read(LAST).why, read(LAST).tries, read(LAST).message], ['install', 1, 'ERROR: sqm-scripts: network error']);

	// sqm-scripts itself went in, one of its dependencies did not: not done.
	global.FAKE.files['/lib/apk/db/installed'] = DB18 + pkg('sqm-scripts');
	global.FAKE.system = [];
	global.FAKE.wall = T0 + 200;
	run.main('tick');
	eq(ran("add '\\''sqm-scripts'\\''"), 1);
	eq(read(WANT).features, ['sqm']);
});

/* ── adopt ───────────────────────────────────────────────────────────── */

test('adopt: installed features leave the list, https-dns-proxy is taken over', () => {
	setup(DB18 + pkg('sqm-scripts') + pkg('https-dns-proxy'), conf({ 'https-dns-proxy': { config: sec('main', { force_dns: '1' }), cfg02: sec('https-dns-proxy', { resolver_url: 'https://dns.google/dns-query' }) } }), {
		'/etc/init.d/https-dns-proxy': 'x', '/etc/config/sqm.apk-new': 'x', '/etc/crontabs/root': '* * * * * /usr/libexec/orbo-packages tick\n',
	});
	want(['mwan3', 'sqm', 'doh']);
	run.main('adopt');
	eq(read(WANT).features, ['mwan3']);
	ok(cron());
	eq(global.FAKE.uciconf['https-dns-proxy'].config.force_dns, '0');
	eq(global.FAKE.uciconf['https-dns-proxy'].cfg02, null, 'no instance until DNS over HTTPS is on');
	eq(global.FAKE.files['/etc/config/sqm.apk-new'], null);
});

/** The router right after the stock https-dns-proxy started: dnsmasq points at it. `o`: options of `main`. */
const stock_proxy = (ports, o) => {
	const servers = map(ports, (p) => `127.0.0.1#${p}`), hdp = { config: sec('main', { force_dns: '1', dnsmasq_config_update: '*', ...(o ?? {}) }) };

	for (let i, p in ports)
		hdp[`cfg0${i}`] = sec('https-dns-proxy', { resolver_url: 'https://dns.example/dns-query', listen_port: `${p}` });

	return conf({
		'https-dns-proxy': hdp,
		dhcp: { cfg01: sec('dnsmasq', { noresolv: '1', server: ['/lan.example/192.0.2.9', ...servers], doh_server: servers, doh_backup_server: ['198.51.100.1'], doh_backup_noresolv: '-1' }) },
	});
};
const JOB = (pkgs) => ({ '/etc/init.d/https-dns-proxy': 'x', '/tmp/orbo/packages/jobs/j5/meta.json': sprintf('%J', { id: 'j5', action: 'install', packages: pkgs, started: T0 }) });
const left = () => filter(keys(global.FAKE.uciconf.dhcp.cfg01), (k) => index(k, 'doh_') == 0);

test('DNS over HTTPS never turns itself on: Orbo installed the package, its defaults are undone', () => {
	setup(DB18 + pkg('https-dns-proxy'), stock_proxy([5053, 5054]), JOB(['https-dns-proxy']));
	global.FAKE.listings['/tmp/orbo/packages/jobs'] = ['j5'];
	run.main('adopt');

	const u = global.FAKE.uciconf;

	eq(u.dhcp.cfg01.server, ['/lan.example/192.0.2.9']);
	eq(left(), []);
	eq([u['https-dns-proxy'].cfg00, u['https-dns-proxy'].config.force_dns, u['https-dns-proxy'].config.dnsmasq_config_update], [null, '0', '-']);
});

test('https-dns-proxy already in use before Orbo: encrypted DNS stays on', () => {
	// Orbo's own install (`doh`), or its job for something else. Ports of their own too.
	for (let cmd in ['doh', 'adopt'])
		for (let ports in [[5053, 5054], [5353]]) {
			setup(DB18 + pkg('https-dns-proxy'), stock_proxy(ports), JOB(['mwan3']));
			global.FAKE.listings['/tmp/orbo/packages/jobs'] = ['j5'];
			run.main(cmd);

			const u = global.FAKE.uciconf;

			eq(u.dhcp.cfg01.server, ['/lan.example/192.0.2.9', ...map(ports, (p) => `127.0.0.1#${p}`)], cmd);
			eq([u.dhcp.cfg01.noresolv, left()], ['1', []]);
			eq(u['https-dns-proxy'].cfg00.resolver_url, 'https://dns.example/dns-query');
			eq([u['https-dns-proxy'].config.dnsmasq_config_update, u['https-dns-proxy'].config.force_dns], ['-', '1'], 'their redirect stays');

			// The next upgrade of Orbo changes nothing more.
			const now = sprintf('%J', u);

			run.main('doh');
			eq(sprintf('%J', u), now);
		}
});

test('https-dns-proxy written by hand, dnsmasq pointed at it by hand: untouched', () => {
	const cfg = stock_proxy([5353], { dnsmasq_config_update: '-' });

	cfg.dhcp.cfg01 = sec('dnsmasq', { '.name': 'cfg01', noresolv: '1', server: ['127.0.0.1#5353'] });
	setup(DB18 + pkg('https-dns-proxy'), cfg, JOB([]));
	run.main('doh');
	eq(global.FAKE.uciconf.dhcp.cfg01.server, ['127.0.0.1#5353']);
	eq(global.FAKE.uciconf['https-dns-proxy'].cfg00.listen_port, '5353');
});

test('adopt: DNS over HTTPS chosen in the wizard starts once the proxy answers', () => {
	const cfg = conf({ 'https-dns-proxy': { config: sec('main', {}) }, orbo: { main: sec('orbo', { configured: '1' }), dns: sec('dns', { doh_pending: 'setup' }) } });

	setup(DB18 + pkg('https-dns-proxy'), cfg, { '/etc/init.d/https-dns-proxy': 'x' });
	want(['doh']);
	global.FAKE.dns_rc = 1;
	run.main('adopt');
	eq(global.FAKE.uciconf.dhcp.cfg01.server, null, 'no answer: the provider\'s DNS stays');
	eq([read(WANT).features, read(LAST).why], [['doh'], 'dns']);

	global.FAKE.dns_rc = 0;
	run.main('adopt');
	eq(global.FAKE.uciconf.dhcp.cfg01.server, ['127.0.0.1#5053', '127.0.0.1#5054']);
	eq(global.FAKE.uciconf.dhcp.cfg01.noresolv, '1');
	eq(global.FAKE.uciconf.orbo.dns.doh_pending, null);
	eq(global.FAKE.files[WANT], null);
	ok(!cron());
});

/* ── upgrade ─────────────────────────────────────────────────────────── */

test('keep and restore: listed, downloaded, put back by name when apk is done', () => {
	setup(DB17, conf(DOH));
	run.main('keep');
	eq(read(WANT).features, ['mwan3', 'sqm', 'wireguard', 'doh']);
	eq(read(WANT).reason, 'upgrade');
	ok(cron());

	const fetched = join(' ', filter(global.FAKE.cmds, (c) => index(c, 'apk fetch') > 0));

	for (let n in ['mwan3', 'libipset13', 'kmod-sched', 'wireguard-tools', 'https-dns-proxy'])
		ok(index(fetched, `'${n}'`) > 0, n);

	ok(index(fetched, "'uhttpd'") < 0);
	ok(index(global.FAKE.printed, 'puts them back') > 0);

	// Meanwhile cron runs: apk's database still says they are installed. They stay on the list.
	run.main('tick');
	eq(length(read(WANT).features), 4);
	eq(global.FAKE.uciconf.dhcp.cfg01.server, ['127.0.0.1#5053', '127.0.0.1#5054']);

	run.main('restore');
	eq(ran('--cache-packages --wait 900 add'), 1, global.FAKE.system);
	ok(read(LAST).upgrading == null);
});

test('keep: nothing to download from (offline) stops at the first', () => {
	setup(DB17, conf());
	global.FAKE.fetch_rc = 1;
	run.main('keep');
	eq(length(filter(global.FAKE.cmds, (c) => index(c, 'apk fetch') > 0)), 1);
	eq(length(read(WANT).features), 4);
});

test('keep: an access point lets them go; from 1.8 nothing happens', () => {
	setup(DB17, conf({ orbo: { mesh: sec('mesh', { role: 'ap' }) } }));
	run.main('keep');
	run.main('restore');
	eq([global.FAKE.files[WANT], ran('apk')], [null, 0]);
	setup(DB18, conf());
	run.main('keep');
	run.main('restore');
	eq([global.FAKE.files[WANT], ran('apk')], [null, 0]);
});

test('reconcile: a firmware image without them; DNS works meanwhile and comes back encrypted', () => {
	setup(DB18, conf({ ...DOH, 'https-dns-proxy': { config: sec('main', {}), orbo_doh1: sec('https-dns-proxy', { resolver_url: 'https://dns.example/dns-query', bootstrap_dns: '192.0.2.1', listen_port: '5053' }) } }));
	run.main('reconcile');
	eq(read(WANT).features, ['doh']);
	eq([global.FAKE.uciconf.dhcp.cfg01.server, global.FAKE.uciconf.dhcp.cfg01.noresolv], [null, null]);
	eq(global.FAKE.uciconf.orbo.dns.doh_pending, 'paused');

	global.FAKE.files['/lib/apk/db/installed'] = DB18 + pkg('https-dns-proxy');
	global.FAKE.files['/etc/init.d/https-dns-proxy'] = 'x';
	run.main('adopt');
	eq(global.FAKE.uciconf.dhcp.cfg01.server, ['127.0.0.1#5053']);
	eq(global.FAKE.uciconf['https-dns-proxy'].orbo_doh1.resolver_url, 'https://dns.example/dns-query', 'the chosen provider is kept');
});

test('reconcile: nothing during the first install (orbo is not in apk\'s database yet)', () => {
	setup(pkg('base-files'), conf(DOH));
	run.main('reconcile');
	eq(global.FAKE.files[WANT], null);
});

done();
