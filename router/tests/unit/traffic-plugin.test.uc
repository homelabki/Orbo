// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives the cron sampler (router/libexec/orbo-traffic) and the rpcd plugin
// (router/ucode/orbo-traffic.uc) against fake files, ubus and nft (#41): sampling produces series,
// counters from nft or nlbwmon, the nft table is loaded and kept up to date, persistence is off by
// default and writes flash at most once per hour.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

global.time = () => global.FAKE.wall;

const DIR = '/tmp/orbo/traffic';
const DB = '/etc/orbo/traffic.json';
const T0 = 1795350000 - 1795350000 % 3600 + 60;	// one minute into an hour

const DUMP = { interface: [
	{ interface: 'lan', up: true, l3_device: 'br-lan', route: [] },
	{ interface: 'wan', up: true, l3_device: 'eth1', route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.0.3.2' }] },
	{ interface: 'wan6', up: true, l3_device: 'eth1', route: [{ target: '::', mask: 0, nexthop: 'fe80::1' }] },
] };

function nft_doc(wan, up, down) {
	const elems = (m) => map(keys(m), (ip) => ({ elem: { val: ip, counter: { packets: 1, bytes: m[ip] } } }));

	return sprintf('%J', { nftables: [
		{ metainfo: { version: '1.1.1' } },
		{ set: { family: 'inet', name: 'wan', table: 'orbo', type: 'ifname', elem: wan } },
		{ set: { family: 'inet', name: 'up4', table: 'orbo', type: 'ipv4_addr', elem: elems(up) } },
		{ set: { family: 'inet', name: 'down4', table: 'orbo', type: 'ipv4_addr', elem: elems(down) } },
		{ set: { family: 'inet', name: 'up6', table: 'orbo', type: 'ipv6_addr' } },
		{ set: { family: 'inet', name: 'down6', table: 'orbo', type: 'ipv6_addr' } },
	] });
}

/** A router with counters that the test moves forward. */
function router() {
	const F = {
		wall: T0,
		files: {},
		dirs: {},
		exec: { '/usr/sbin/nft': true },
		uciconf: { orbo: { main: { '.type': 'orbo' } } },
		cmds: [],
		table: null,	// nft table: { wan, up, down } or null when not loaded
		nft_fails: false,
		nlbw: null,
	};

	F.call = (obj, method) => obj == 'network.interface' && method == 'dump' ? DUMP : null;
	F.popen = (cmd) => {
		if (cmd == '/usr/sbin/nft -j list table inet orbo 2>/dev/null')
			return F.table ? { out: nft_doc(F.table.wan, F.table.up, F.table.down), rc: 0 } : { out: '', rc: 1 };

		if (cmd == `/usr/sbin/nft -f ${DIR}/orbo.nft 2>&1`) {
			if (F.nft_fails)
				return { out: 'Error: Could not process rule: No such file or directory', rc: 1 };

			const m = match(F.files[`${DIR}/orbo.nft`], /elements = \{ ([^}]*) \}/);

			F.table = { wan: m ? map(split(m[1], ', '), (s) => json(s)) : [], up: {}, down: {} };
			return { out: '', rc: 0 };
		}

		if (cmd == `/usr/sbin/nft -f ${DIR}/wan.nft 2>/dev/null`) {
			const m = match(F.files[`${DIR}/wan.nft`], /add element inet orbo wan \{ ([^}]*) \}/);

			F.table.wan = m ? map(split(m[1], ', '), (s) => json(s)) : [];
			return { out: '', rc: 0 };
		}

		if (cmd == '/usr/sbin/nft delete table inet orbo 2>/dev/null') {
			F.table = null;
			return { out: '', rc: 0 };
		}

		if (cmd == '/usr/sbin/nlbw -c json -g mac 2>/dev/null')
			return F.nlbw ? { out: sprintf('%J', F.nlbw), rc: 0 } : { out: '', rc: 1 };

		return { out: '', rc: 127 };
	};
	F.set = (dev, rx, tx) => {
		F.files[`/sys/class/net/${dev}/statistics/rx_bytes`] = `${rx}\n`;
		F.files[`/sys/class/net/${dev}/statistics/tx_bytes`] = `${tx}\n`;
	};
	F.files['/proc/net/arp'] =
		'IP address       HW type     Flags       HW address            Mask     Device\n' +
		'192.168.1.42     0x1         0x2         8c:79:f5:1a:22:41     *        br-lan\n';
	F.files['/etc/crontabs/root'] = '# user jobs\n* * * * * /usr/libexec/orbo-traffic sample\n';
	F.set('eth1', 0, 0);
	F.set('br-lan', 0, 0);

	return F;
}

global.FAKE = router();
global.ORBO_TRAFFIC_TEST = true;

const here = sourcepath(0, true);
const sampler = loadfile(here + '/../../libexec/orbo-traffic')();
const api = loadfile(here + '/../../ucode/orbo-traffic.uc')()['orbo.traffic'];

function call(method, args) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => push(replies, { code: code ?? 0, data }),
	};
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

/** One sampler run per minute (the clock moves first); `traffic(i)` moves the counters before run i. */
function minutes(n, traffic) {
	for (let i = 0; i < n; i++) {
		global.FAKE.wall += 60;
		traffic?.(i);
		sampler.sample();
	}
}

const file = (name) => json(global.FAKE.files[`${DIR}/${name}.json`] ?? 'null');

test('signature: methods and argument types', () => {
	eq(sort(keys(api)), ['configure', 'series', 'settings', 'summary']);
	eq(api.series.args, { scope: '', id: '', range: '', step: 0 });
	eq(api.configure.args, { persist: false });
});

test('the first run loads the nft table with the WAN devices and only sets the base', () => {
	global.FAKE = router();
	minutes(1);

	eq(global.FAKE.table, { wan: ['eth1'], up: {}, down: {} });
	ok(index(global.FAKE.files[`${DIR}/orbo.nft`], 'hook forward') >= 0);
	ok(!global.FAKE.dirs[`${DIR}/lock`], 'lock released');

	const st = file('state');

	eq(st.t, T0 + 60);
	eq(st.src, 'nft');
	eq(st.ifaces, { lan: { dev: 'br-lan', role: 'lan', rx: 0, tx: 0 }, wan: { dev: 'eth1', role: 'wan', rx: 0, tx: 0 } });
	eq(file('m1'), null, 'nothing closed yet');
	eq(filter(global.FAKE.cmds, (c) => index(c, 'nlbw') >= 0), [], 'nlbwmon not installed: never run');
	eq(global.FAKE.files[DB], null, 'no flash write');
});

test('sampling produces series and a summary', () => {
	global.FAKE = router();

	let rx = 0;

	minutes(10, (i) => {
		rx += 6000000;
		global.FAKE.set('eth1', rx, rx / 10);
		global.FAKE.set('br-lan', rx / 10, rx);

		if (global.FAKE.table) {
			global.FAKE.table.down['192.168.1.42'] = rx / 2;
			global.FAKE.table.up['192.168.1.42'] = rx / 20;
			global.FAKE.table.down['192.168.1.77'] = rx / 4;
		}
	});

	const now = global.FAKE.wall;
	const m1 = file('m1');

	ok(m1 && length(m1.s['t'].d) == 1440, '1-minute ring in RAM');
	eq(keys(m1.s), ['i:lan', 'i:wan', 't']);

	const s = call('series', { scope: 'interface', id: 'wan', range: '1h' });

	eq(s.code, 0);
	eq(s.data.step, 60);
	eq(length(s.data.down), 60);
	// 10 runs, 9 deltas; the minute running now has nothing yet.
	eq(slice(s.data.down, 49), [0, 6000000, 6000000, 6000000, 6000000, 6000000, 6000000, 6000000, 6000000, 6000000, 0]);
	eq(s.data.up[58], 600000);

	const lan = call('series', { scope: 'interface', id: 'lan', range: '1h' }).data;

	eq(lan.down[58], 6000000, 'LAN download is what the router sends to the LAN');

	const sum = call('summary', {}).data;

	eq(sum.now, now);
	eq(sum.source, 'nft');
	eq(sum.day.down, 9 * 6000000);
	eq(sum.rate, { down: 100000, up: 10000 });
	eq(map(sum.clients, (c) => [c.id, c.mac, c.ip, c.day.down]), [
		// New nft elements count from zero: everything they hold.
		['8C:79:F5:1A:22:41', '8C:79:F5:1A:22:41', '192.168.1.42', 30000000],
		['192.168.1.77', null, '192.168.1.77', 15000000],
	]);
	eq(sum.clients_total, 2);
	eq(map(sum.interfaces, (i) => [i.name, i.role, i.device]), [['lan', 'lan', 'br-lan'], ['wan', 'wan', 'eth1']]);

	const c = call('series', { scope: 'client', id: '8C:79:F5:1A:22:41', range: '1h' }).data;

	eq(c.step, 300);
	eq(length(c.down), 12);

	eq(call('summary', { limit: 1 }).data.clients_total, 2);
	eq(length(call('summary', { limit: 1 }).data.clients), 1);
});

test('series and summary argument errors', () => {
	eq(call('series', { scope: 'interface' }), { code: 2, data: { error: { kind: 'invalid', message: 'invalid series query', fields: { id: 'required' } } } });
	eq(call('series', { range: '30d', step: 60 }).data.error.fields, { step: 'bad-value' });
	eq(call('summary', { limit: 9999 }).data.error.fields, { limit: 'out-of-range' });
	eq(call('series', {}).data.step, 3600, 'defaults: total, 24 h, hourly');
});

test('the WAN set follows the interfaces, without reloading the table', () => {
	global.FAKE = router();
	minutes(1);
	global.FAKE.table.wan = ['eth9'];
	global.FAKE.table.up['192.168.1.42'] = 5;
	minutes(1);

	eq(global.FAKE.table, { wan: ['eth1'], up: { '192.168.1.42': 5 }, down: {} });
	eq(length(filter(global.FAKE.cmds, (c) => index(c, 'orbo.nft') >= 0)), 1, 'table loaded once');
});

test('nft unavailable: interfaces still sampled, clients skipped', () => {
	global.FAKE = router();
	global.FAKE.nft_fails = true;
	minutes(2, (i) => global.FAKE.set('eth1', i * 1000, i * 100));

	eq(file('state').src, 'none');
	ok(file('state').nft_error, 'the nft error is remembered (logged once)');
	eq(call('summary', {}).data.source, 'none');
	eq(call('series', { scope: 'interface', id: 'wan', range: '1h' }).data.down[58], 1000);
});

test('nlbwmon, when it runs, replaces the nft counters', () => {
	global.FAKE = router();
	minutes(1);
	ok(global.FAKE.table, 'nft first');

	global.FAKE.exec['/usr/sbin/nlbw'] = true;
	global.FAKE.nlbw = { columns: ['mac', 'rx_bytes', 'tx_bytes'], data: [['8c:79:f5:1a:22:41', 1000, 100]] };
	minutes(1);
	eq(global.FAKE.table, null, 'Orbo table removed');
	eq(file('state').src, 'nlbwmon');

	global.FAKE.nlbw.data[0] = ['8c:79:f5:1a:22:41', 61000, 700];
	minutes(5);

	const sum = call('summary', {}).data;

	eq(sum.source, 'nlbwmon');
	eq(map(sum.clients, (c) => [c.id, c.ip, c.day.down, c.day.up]), [['8C:79:F5:1A:22:41', '192.168.1.42', 60000, 600]]);
});

test('a second run while one is busy does nothing; a stale lock is broken', () => {
	global.FAKE = router();
	global.FAKE.dirs[DIR] = T0;
	global.FAKE.dirs[`${DIR}/lock`] = T0;
	sampler.sample();
	eq(global.FAKE.files[`${DIR}/state.json`], null);

	global.FAKE.wall = T0 + 301;
	sampler.sample();
	ok(global.FAKE.files[`${DIR}/state.json`], 'ran after the lock went stale');
});

test('settings: off by default, cron line reported', () => {
	global.FAKE = router();
	minutes(1);

	eq(call('settings').data, {
		persist: false, save_interval: 3600, db: DB, source: 'nft', nlbwmon: false, cron: true, last_sample: T0 + 60,
	});

	global.FAKE.files['/etc/crontabs/root'] = '#* * * * * /usr/libexec/orbo-traffic sample\n';
	eq(call('settings').data.cron, false, 'commented out');
});

test('persistence: hourly at most, removed when turned off, restored after reboot', () => {
	global.FAKE = router();

	let rx = 0;
	const tick = () => {
		rx += 60000;
		global.FAKE.set('eth1', rx, rx);
	};

	// Two hours with persistence off: never written.
	minutes(120, tick);
	eq(global.FAKE.files[DB], null);
	eq(length(filter(keys(global.FAKE.files), (f) => substr(f, 0, 10) == '/etc/orbo/')), 0, 'nothing on flash');

	// Turning it on writes once, right away.
	let r = call('configure', { persist: true });

	eq(r.code, 0);
	eq(r.data.persist, true);
	eq(global.FAKE.uciconf.orbo.traffic, { '.type': 'traffic', persist: '1' });
	eq(global.FAKE.commits, ['orbo']);
	ok(global.FAKE.files[DB], 'saved');
	eq(r.data.saved_at, global.FAKE.wall);
	eq(call('configure', { persist: true }).data.saved_at, global.FAKE.wall, 'no second write');

	const first = global.FAKE.mtimes[DB];
	let writes = 0, last = first;

	// Three more hours: one write per hour, at most.
	minutes(180, () => {
		tick();

		if (global.FAKE.mtimes[DB] != last) {
			writes++;
			ok(global.FAKE.mtimes[DB] - last >= 3600, 'an hour between writes');
			last = global.FAKE.mtimes[DB];
		}
	});
	if (global.FAKE.mtimes[DB] != last)
		writes++;

	eq(writes, 2, 'two more writes in 3 hours (the first hour boundary came too soon)');

	const saved = json(global.FAKE.files[DB]);

	eq(saved.v, 1);
	ok(length(saved.h1.s.t.d) == 720, 'the hourly ring');

	// Reboot: RAM is empty, the hourly history comes back from flash.
	for (let f in keys(global.FAKE.files))
		if (substr(f, 0, length(DIR)) == DIR)
			delete global.FAKE.files[f];

	global.FAKE.dirs = {};
	rx = 0;
	global.FAKE.set('eth1', 0, 0);
	minutes(1);

	const month = call('summary', {}).data.month;

	ok(month.down >= 240 * 60000, `history restored (${month.down})`);

	// Off: the file goes away and stays away.
	r = call('configure', { persist: false });
	eq(r.data.persist, false);
	eq(global.FAKE.files[DB], null);
	eq(r.data.saved_at, null);
	minutes(120, tick);
	eq(global.FAKE.files[DB], null);

	eq(call('configure', {}).data.error.fields, { persist: 'required' });
});

done();
