// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Data allowance per uplink (#363): router/lib/orbo/allowance.uc, then the cron script
// (router/libexec/orbo-allowance) and orbo.allowance (router/ucode/orbo-allowance.uc) against fake
// files, UCI, netifd and nft.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as A from 'orbo.allowance';
import * as P from 'orbo.parental';
import * as N from 'orbo.notify';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const GB = 1000000000;
const PARIS = P.parse_tz('CET-1CEST,M3.5.0,M10.5.0/3');
const UTC = P.parse_tz('UTC0');

/** Unix time of a UTC date. */
function at(y, m, d, h, min) {
	return P.days_from_civil(y, m, d) * 86400 + (h ?? 0) * 3600 + (min ?? 0) * 60;
}

/* ── periods ─────────────────────────────────────────────────────────── */

test('a period starts on the reset day, at local midnight', () => {
	const p = A.period(15, PARIS, at(2026, 12, 25, 10));

	eq([p.start, p.end], [at(2026, 12, 14, 23), at(2027, 1, 14, 23)]);
	// 23:30 UTC on the 14th is already the 15th in Paris; not in UTC.
	eq(A.period(15, PARIS, at(2026, 12, 14, 23, 30)).key, p.key);
	eq(A.period(15, UTC, at(2026, 12, 14, 23, 30)).key, p.key - 1);
	// Summer time: midnight is 22:00 UTC.
	eq(A.period(1, PARIS, at(2026, 7, 10)).start, at(2026, 6, 30, 22));
	// A period across the change of hour.
	eq(A.period(15, PARIS, at(2026, 3, 20)).end, at(2026, 4, 14, 22));
});

test('days 29 to 31 fall on the last day of a shorter month', () => {
	eq(A.period(31, UTC, at(2027, 2, 27)).end, at(2027, 2, 28));
	eq(A.period(31, UTC, at(2027, 2, 28)).start, at(2027, 2, 28));
	eq(A.period(31, UTC, at(2027, 2, 28)).end, at(2027, 3, 31));
	eq(A.period(30, UTC, at(2028, 2, 29)).start, at(2028, 2, 29));	// leap year
	eq(A.period(29, UTC, at(2028, 3, 1)).start, at(2028, 2, 29));
	eq(A.period(31, UTC, at(2027, 4, 30, 12)).start, at(2027, 4, 30));
	eq(A.period(31, UTC, at(2027, 1, 5)).start, at(2026, 12, 31));

	// No day without a period, none in two: every period ends where the next starts.
	for (let day in [1, 28, 29, 30, 31]) {
		let prev = null, bad = 0;

		for (let t = at(2027, 1, 1); t < at(2029, 1, 1); t += 86400) {
			const p = A.period(day, PARIS, t);

			if (t < p.start || t >= p.end || (prev && p.key != prev.key && p.start != prev.end))
				bad++;

			prev = p;
		}

		eq(bad, 0, `day ${day}`);
	}
});

/* ── counting ────────────────────────────────────────────────────────── */

const T0 = at(2026, 12, 10, 12);

/** Observation: `rx`, `tx` of device `dev` (ifindex `idx`) for wwan, `min` minutes after T0. */
function obs(min, dev, idx, rx, tx, more) {
	return {
		now: T0 + min * 60, mono: 10000 + min * 60, boot: 'b1', synced: true, tz: UTC, hold: false,
		devs: dev ? { wwan: { dev, idx, rx, tx } } : {}, names: ['lo', 'eth0', ...(dev ? [dev] : [])],
		...(more ?? {}),
	};
}

function cfg(over) {
	return { wwan: { limit: 100 * GB, day: 1, cutoff: false, ...(over ?? {}) } };
}

const fresh = () => A.check_state(null);
const used = (st) => st.uplinks.wwan.used;

test('/proc/net/dev', () => {
	const d = A.parse_net_dev(`Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo:    1200      10    0    0    0     0          0         0     1200      10    0    0    0     0       0          0
 wwan0:98765432100  90    0    0    0     0          0         0  1234567      80    0    0    0     0       0          0
`);

	eq(d, { lo: { rx: 1200, tx: 1200 }, wwan0: { rx: 98765432100, tx: 1234567 } });
});

test('download and upload are counted from the moment the allowance is set', () => {
	const st = fresh();

	A.step(st, cfg(), obs(0, 'wwan0', 7, 5000, 1000));
	eq(used(st), 0);
	A.step(st, cfg(), obs(1, 'wwan0', 7, 5400, 1100));
	eq(used(st), 500);
	A.step(st, cfg(), obs(2, null));	// uplink down
	A.step(st, cfg(), obs(3, 'wwan0', 7, 5500, 1100));
	eq(used(st), 600);
});

test('counter reset, new device, rename, move to another port', () => {
	const st = fresh();

	A.step(st, cfg(), obs(0, 'wwan0', 7, 5000, 1000));
	A.step(st, cfg(), obs(1, 'wwan0', 7, 300, 1010));
	eq(used(st), 310, 'one direction restarted');
	A.step(st, cfg(), obs(2, 'wwan0', 9, 9000, 50));
	eq(used(st), 310 + 9050, 'the device was created again');
	A.step(st, cfg(), obs(3, 'modem', 9, 9100, 60));
	eq(used(st), 310 + 9050 + 110, 'renamed: the same ifindex');
	A.step(st, cfg(), obs(4, 'wwan1', 12, 40, 2));
	eq(used(st), 310 + 9050 + 110 + 42, 'another device that did not exist before');
	A.step(st, cfg(), obs(5, 'eth0', 2, 777777, 888888));
	eq(used(st), 9512, 'moved to a device with a past: start there');
	A.step(st, cfg(), obs(6, 'eth0', 2, 777778, 888888));
	eq(used(st), 9513);
});

test('a glitch faster than any link is not traffic', () => {
	const st = fresh();

	A.step(st, cfg(), obs(0, 'wwan0', 7, 0, 0));
	A.step(st, cfg(), obs(1, 'wwan0', 7, 4000 * GB, 0));
	eq(used(st), 0);
});

test('a restart: what the device counted since boot is added, also when it comes up later', () => {
	const st = fresh();

	A.step(st, cfg(), obs(0, 'wwan0', 7, 5000, 0));
	A.step(st, cfg(), obs(1, 'wwan0', 7, 6000, 0));

	const flash = sprintf('%J', A.snapshot(st));
	let s2 = A.check_state(json(flash));

	A.step(s2, cfg(), obs(9, 'wwan0', 7, 70000, 0, { boot: 'b2', mono: 40 }));
	eq(used(s2), 71000, 'more than the old counter, same ifindex');

	s2 = A.check_state(json(flash));
	A.step(s2, cfg(), obs(9, null, null, 0, 0, { boot: 'b2', mono: 20 }));
	A.step(s2, cfg(), obs(10, 'wwan0', 7, 70000, 0, { boot: 'b2', mono: 80 }));
	eq(used(s2), 71000, 'up only at the second run');

	// RAM lost without a restart: counted from the saved counters.
	s2 = A.check_state(json(flash));
	A.step(s2, cfg(), obs(9, 'wwan0', 7, 6500, 0));
	eq(used(s2), 1500);
});

/* ── period changes and the clock ────────────────────────────────────── */

test('the reset day starts a new count; alerts may come again', () => {
	const st = fresh(), c = cfg({ limit: 1000, day: 11 });

	A.step(st, c, obs(0, 'wwan0', 7, 0, 0));
	eq(A.step(st, c, obs(1, 'wwan0', 7, 2000, 0)).alerts, [{ id: 'wwan', kind: 'full' }]);

	const r = A.step(st, c, obs(12 * 60, 'wwan0', 7, 2100, 0));

	eq([used(st), r.events, r.alerts], [100, [{ id: 'wwan', kind: 'reset' }], []]);
	eq(A.step(st, c, obs(12 * 60 + 1, 'wwan0', 7, 2950, 0)).alerts, [{ id: 'wwan', kind: 'warn' }]);
});

test('a wrong clock at boot never resets the period', () => {
	const st = fresh();

	A.step(st, cfg(), obs(0, 'wwan0', 7, 0, 0));
	A.step(st, cfg(), obs(1, 'wwan0', 7, 5000, 0));

	// Behind (1970, or the date of the last saved file) and ahead, before any time server answered.
	for (let now in [100, at(2026, 9, 1), at(2031, 5, 5)]) {
		const s2 = A.check_state(json(sprintf('%J', A.snapshot(st))));
		const o = { boot: 'b2', synced: false, now };

		A.step(s2, cfg(), obs(5, 'wwan0', 7, 10, 0, { ...o, mono: 30 }));
		eq(used(s2), 5010, `clock at ${now}`);
		A.step(s2, cfg(), obs(6, 'wwan0', 7, 30, 0, { boot: 'b2', mono: 90 }));
		eq(used(s2), 5030, 'after the time server answered');
	}
});

test('a new month that began while the router was off: only what it counted since goes to it', () => {
	const st = fresh();

	A.step(st, cfg(), obs(0, 'wwan0', 7, 0, 0));
	A.step(st, cfg(), obs(1, 'wwan0', 7, 5000, 0));
	A.step(st, cfg(), obs(2, 'wwan0', 7, 10, 0, { boot: 'b2', mono: 30, synced: false }));
	A.step(st, cfg(), obs(3, 'wwan0', 7, 30, 0, { boot: 'b2', mono: 90, now: at(2027, 1, 2) }));
	eq(used(st), 30);
});

test('a clock that was ahead and is set right takes the period up again', () => {
	const st = fresh(), c = cfg({ limit: 10000 });

	A.step(st, c, obs(0, 'wwan0', 7, 0, 0));
	A.step(st, c, obs(1, 'wwan0', 7, 9000, 0));
	A.step(st, c, obs(2, 'wwan0', 7, 9100, 0, { now: at(2027, 3, 1) }));
	eq(used(st), 100);

	const r = A.step(st, c, obs(3, 'wwan0', 7, 9200, 0));

	eq([used(st), r.alerts], [9200, []], 'the 80 % alert is not given twice');
});

test('without a time server the clock is trusted after an hour', () => {
	eq([A.clock_ok(false, 60, T0), A.clock_ok(false, 3600, T0), A.clock_ok(true, 60, T0), A.clock_ok(true, 9999, 100)],
		[false, true, true, false]);
});

test('another reset day or time zone moves the dates, not the count', () => {
	const st = fresh();

	A.step(st, cfg(), obs(0, 'wwan0', 7, 0, 0));
	A.step(st, cfg(), obs(1, 'wwan0', 7, 5000, 0));
	A.step(st, cfg({ day: 9 }), obs(2, 'wwan0', 7, 5000, 0));
	eq(used(st), 5000);
	A.step(st, cfg({ day: 20 }), obs(3, 'wwan0', 7, 5000, 0));
	eq(used(st), 5000);
	A.step(st, cfg({ day: 20 }), obs(4, 'wwan0', 7, 5000, 0, { tz: PARIS }));
	eq(used(st), 5000);
});

/* ── alerts and cut-off ──────────────────────────────────────────────── */

test('80 % then 100 %, once each', () => {
	const st = fresh(), c = cfg({ limit: 1000 });
	const run = (min, rx) => map(A.step(st, c, obs(min, 'wwan0', 7, rx, 0)).alerts, (a) => a.kind);

	eq([run(0, 0), run(1, 799), run(2, 800), run(3, 900), run(4, 1000), run(5, 1500)], [[], [], ['warn'], [], ['full'], []]);

	// A higher limit arms them again, for that limit.
	c.wwan.limit = 2000;
	eq([run(6, 1500), run(7, 1600), run(8, 2000)], [[], ['warn'], ['full']]);
});

test('cut at 100 % only when asked, after the alert had time to leave; lifted by hand, then by the reset', () => {
	const st = fresh();
	let c = cfg({ limit: 1000, day: 11 });
	const run = (min, rx, more) => A.step(st, c, obs(min, 'wwan0', 7, rx, 0, more));

	run(0, 0);
	run(1, 1000);
	run(2, 1000);
	eq(A.cut_devices(st), [], 'off by default');

	c.wwan.cutoff = true;
	c.wwan.limit = 1100;
	run(2, 1000);
	run(3, 1100);
	eq([st.uplinks.wwan.cut, st.uplinks.wwan.cut_at != null], [null, true], 'a moment for the notification');
	run(4, 1100, { hold: true });
	eq(A.cut_devices(st), [], 'not while a change waits for Keep');
	eq(run(5, 1100).events, [{ id: 'wwan', kind: 'cut' }]);
	eq(A.cut_devices(st), ['wwan0']);

	ok(A.lift(st, 'wwan', true));
	eq(run(6, 1150).events, [{ id: 'wwan', kind: 'lifted' }]);
	run(7, 5000);
	eq(A.cut_devices(st), [], 'stays lifted');

	A.lift(st, 'wwan', false);
	run(8, 5000);
	eq(A.cut_devices(st), ['wwan0'], 'cut again');

	// The reset day lifts it, and what was lifted by hand is cut again next month.
	const r = run(12 * 60, 5000);

	eq([map(r.events, (e) => e.kind), A.cut_devices(st)], [['reset', 'lifted'], []]);
});

test('never cuts a device the LAN uses, or on a clock that is not set', () => {
	const c = cfg({ limit: 100, cutoff: true });
	let st = fresh();
	const lan = (min, rx) => A.step(st, c, { ...obs(min, 'br-lan', 3, rx, 0), devs: { wwan: { dev: 'br-lan', idx: 3, rx, tx: 0, lan: true } } });

	lan(0, 0);
	lan(1, 5000);
	lan(3, 5000);
	eq(A.cut_devices(st), []);

	st = fresh();
	A.step(st, c, obs(0, 'wwan0', 7, 0, 0, { synced: false, mono: 60 }));
	A.step(st, c, obs(5, 'wwan0', 7, 5000, 0, { synced: false, mono: 360 }));
	eq([A.cut_devices(st), st.uplinks.wwan.a100], [[], null]);
});

test('the operator\'s figure replaces the count and arms what is above it', () => {
	const st = fresh(), c = cfg({ limit: 1000, cutoff: true });

	A.step(st, c, obs(0, 'wwan0', 7, 0, 0));
	A.step(st, c, obs(1, 'wwan0', 7, 1000, 0));
	A.step(st, c, obs(3, 'wwan0', 7, 1000, 0));
	eq(A.cut_devices(st), ['wwan0']);
	ok(A.correct(st, c, 'wwan', 500));
	eq(A.step(st, c, obs(3, 'wwan0', 7, 1000, 0)).events, [{ id: 'wwan', kind: 'lifted' }]);
	eq(A.step(st, c, obs(4, 'wwan0', 7, 1300, 0)).alerts, [{ id: 'wwan', kind: 'warn' }]);
	ok(!A.correct(st, c, 'wan', 5), 'no allowance there');
});

test('the cut-off table: no input hook, answers and the network behind the uplink stay', () => {
	const t = A.ruleset(['pppoe-wan', 'wwan0'], false);

	ok(index(t, 'hook input') < 0 && index(t, 'hook prerouting') < 0);
	ok(index(t, 'elements = { "pppoe-wan", "wwan0" }') > 0);

	const out = split(t, 'chain output')[1];

	ok(index(out, 'echo-request drop') < index(out, 'ct direction reply accept'));
	ok(index(out, 'ct direction reply accept') < index(out, 'th dport 53 drop'));
	ok(index(A.ruleset(['wwan0'], true), 'th dport 53 accept') > 0);

	// Every rule is limited to the uplinks that are cut.
	for (let l in split(t, '\n'))
		if (match(l, /(accept|drop|reject.*)$/) && !match(l, /policy/))
			ok(index(l, '@cut') > 0, l);
});

test('flash: once an hour, sooner in heavy use, at once when something happened', () => {
	const st = fresh(), c = cfg();
	const run = (min, rx) => A.step(st, c, obs(min, 'wwan0', 7, rx, 0));

	run(0, 0);
	A.saved(st);
	run(59, 5000);
	eq(A.save_due(st, false), false);
	run(60, 5000);
	eq(A.save_due(st, false), true);
	A.saved(st);
	run(200, 5000);
	eq(A.save_due(st, false), false, 'nothing new to save');
	run(205, 5000 + 2 * GB);
	eq(A.save_due(st, false), true);
	A.saved(st);
	run(212, 5000 + 5 * GB);
	eq(A.save_due(st, false), false, '3 % in 7 minutes');
	run(215, 5000 + 5 * GB);
	eq(A.save_due(st, false), true, 'after 10 minutes');
	A.saved(st);
	eq(A.save_due(st, true), true);
});

/* ── settings ────────────────────────────────────────────────────────── */

test('config and set arguments', () => {
	eq(A.config({
		wan: { enabled: '1', limit_mb: '5000', reset_day: '42' },
		wan2: { enabled: '0', limit_mb: '5000' },
		wwan: { enabled: '1', limit_mb: 'x' },
		lan: { enabled: '1', limit_mb: '1' },
	}), { wan: { limit: 5 * GB, day: 1, cutoff: false } });
	eq(A.config(null), {});

	eq(A.check_set({ uplink: 'wwan', enabled: true, limit_mb: 50000, reset_day: 31, cutoff: true, correct: false, used_mb: 0 }),
		[{ enabled: '1', limit_mb: '50000', reset_day: '31', cutoff: '1' }, null]);
	eq(A.check_set({ uplink: 'wan', enabled: true, limit_mb: 1, reset_day: 1, correct: true, used_mb: 12 })[1], 12000000);
	eq(A.check_set({ uplink: 'wan', enabled: false, limit_mb: 0 }), [{ enabled: '0' }, null]);
	eq(A.check_set({ uplink: 'lan', enabled: true })[1], { uplink: 'bad-value' });
	eq(A.check_set({ uplink: 'wan', enabled: true, limit_mb: 0, reset_day: 32, correct: true, used_mb: -1 })[1],
		{ limit_mb: 'out-of-range', reset_day: 'out-of-range', used_mb: 'out-of-range' });
});

/* ── the script and the plugin ───────────────────────────────────────── */

const BUS = '/proc/net/dev', DB = '/etc/orbo/allowance.json', RAM = '/tmp/orbo/allowance/state.json';
const NFT = '/tmp/orbo/allowance/cut.nft', QUEUE = '/tmp/orbo/notify/queue.json';

let mono = 5000;
let nft_loaded = false;

global.FAKE = make();
global.time = () => global.FAKE.wall;
global.clock = () => [mono, 0];
global.ORBO_ALLOWANCE_TEST = true;

const here = sourcepath(0, true);
const script = loadfile(here + '/../../libexec/orbo-allowance')();
const api = loadfile(here + '/../../ucode/orbo-allowance.uc')()['orbo.allowance'];

let ran = [];

// The plugin runs the script; the sender is only noted.
global.system = (cmd) => {
	push(ran, cmd);

	const m = match(cmd, /^\/usr\/libexec\/orbo-allowance ([a-z]+) ?([a-z0-9]*) ?([0-9]*)/);

	return m ? script.main(m[1], m[2], m[3]) : 0;
};

function call(method, args) {
	let out = null;
	const r = api[method].call({ args: args ?? {}, reply: (data, code) => { out = [code ?? 0, data]; } });

	return out ?? [0, r];
}

function traffic(rx) {
	global.FAKE.files[BUS] = `  eth0: 5 1 0 0 0 0 0 0 5 1 0 0 0 0 0 0\n wwan0: ${rx} 1 0 0 0 0 0 0 0 1 0 0 0 0 0 0\n`;
}

function minutes(n) {
	global.FAKE.wall += n * 60;
	mono += n * 60;
}

function router() {
	const F = global.FAKE = make();

	F.dirs = {};
	F.wall = T0;
	F.uciconf = {
		network: { wan: { '.type': 'interface' }, wan2: { '.type': 'interface', disabled: '1' }, wwan: { '.type': 'interface' } },
		system: { sys: { '.type': 'system', timezone: 'CET-1CEST,M3.5.0,M10.5.0/3' } },
		orbo: { wwan: { '.type': 'uplink', name: 'My 4G' } },
		orbo_allowance: {},
		orbo_notify: { main: { '.type': 'notify', enabled: '1' }, ntfy: { '.type': 'channel', enabled: '1', topic: 'abc' } },
		firewall: { d: { '.type': 'defaults' } },
	};
	F.files['/proc/sys/kernel/random/boot_id'] = 'boot-1\n';
	F.files['/sys/class/net/wwan0/ifindex'] = '7\n';
	F.files['/proc/net/nf_conntrack'] = '';
	F.files['/tmp/orbo/allowance/synced'] = '';
	F.call = (o, m) => m == 'dump' ? { interface: [
		{ interface: 'lan', up: true, l3_device: 'br-lan' },
		{ interface: 'wwan', up: true, l3_device: 'wwan0', 'ipv4-address': [{ address: '100.70.1.2', mask: 30 }] },
	] } : null;
	F.popen = (cmd) => {
		if (index(cmd, 'nft -f') > 0)
			nft_loaded = true;
		else if (index(cmd, 'nft delete') > 0)
			nft_loaded = false;
		else if (index(cmd, 'nft list') > 0)
			return { out: '', rc: nft_loaded ? 0 : 1 };

		return { out: '', rc: 0 };
	};
	mono = 5000;
	nft_loaded = false;
	ran = [];
	traffic(1000);
}

const wwan = (s) => filter(s[1].uplinks, (u) => u.interface == 'wwan')[0];

test('nothing set: nothing read, nothing written', () => {
	router();
	eq(script.main('tick'), 0);
	eq([global.FAKE.files[RAM], global.FAKE.files[DB], global.FAKE.cmds], [null, null, null]);
	eq(call('status')[1].uplinks, [{ interface: 'wan', enabled: false }, { interface: 'wwan', enabled: false }]);
});

test('from setting it to the cut-off, and back', () => {
	router();

	let s = call('set', { uplink: 'wwan', enabled: true, limit_mb: 1000, reset_day: 15, cutoff: true, correct: true, used_mb: 700 });

	eq(s[0], 0);
	eq(wwan(s), {
		interface: 'wwan', enabled: true, limit: GB, reset_day: 15, cutoff: true, used: 700000000,
		start: at(2026, 11, 14, 23), end: at(2026, 12, 14, 23), state: 'open',
	});
	eq(global.FAKE.commits, ['orbo_allowance'], 'only its own config');

	minutes(1);
	traffic(1000 + 150000000);
	eq(script.main('tick'), 0);

	const q = json(global.FAKE.files[QUEUE]);

	eq([length(q), q[0].event, q[0].kind, q[0].p.iface, q[0].p.cut], [1, 'allowance', 'warn', 'My 4G', false]);

	// 100 %: the notification first, the cut at the next run.
	minutes(1);
	traffic(1000 + 300000000);
	script.main('tick');
	eq([wwan(call('status')).state, global.FAKE.files[NFT]], ['cutting', null]);
	eq(json(global.FAKE.files[QUEUE])[1].p.cut, true);
	eq(json(global.FAKE.files[DB]).uplinks.wwan.used, GB, 'saved at once');

	// Not while a change set waits for Keep.
	global.FAKE.files['/var/run/orbo/apply.json'] = sprintf('%J', { state: 'confirming', deadline: mono + 90 });
	minutes(1);
	script.main('tick');
	eq(wwan(call('status')).state, 'cutting');
	global.FAKE.files['/var/run/orbo/apply.json'] = sprintf('%J', { state: 'idle' });

	minutes(1);
	script.main('tick');
	eq([wwan(call('status')).state, nft_loaded], ['cut', true]);
	ok(index(global.FAKE.files[NFT], '"wwan0"') > 0);
	eq(global.FAKE.files['/proc/net/nf_conntrack'], '100.70.1.2\n', 'open connections forgotten');

	// The table went away (nft flush ruleset): back within a minute.
	nft_loaded = false;
	script.main('tick');
	ok(nft_loaded);

	eq(wwan(call('lift', { uplink: 'wwan', lifted: true })).state, 'lifted');
	eq([nft_loaded, global.FAKE.files[NFT]], [false, null]);
	eq(wwan(call('lift', { uplink: 'wwan', lifted: false })).state, 'cutting');
	minutes(1);
	script.main('tick');
	ok(nft_loaded);

	// A restart: cut again from the first run, before the clock is set, and DNS open for the time servers.
	delete global.FAKE.files[RAM];
	delete global.FAKE.files[NFT];
	delete global.FAKE.files['/tmp/orbo/allowance/synced'];
	global.FAKE.files['/proc/sys/kernel/random/boot_id'] = 'boot-2\n';
	nft_loaded = false;
	mono = 40;
	traffic(100);
	script.main('tick');
	eq([wwan(call('status')).state, wwan(call('status')).used, nft_loaded], ['cut', GB + 100, true]);
	ok(index(global.FAKE.files[NFT], 'th dport 53 accept') > 0);

	// Turned off: nothing left.
	s = call('set', { uplink: 'wwan', enabled: false });
	eq([wwan(s), nft_loaded, global.FAKE.files[DB], global.FAKE.files[RAM]], [{ interface: 'wwan', enabled: false }, false, null, null]);
});

test('errors', () => {
	router();
	eq(call('set', { uplink: 'wan2', enabled: true, limit_mb: 5, reset_day: 1 })[1].error.kind, 'not-found');
	eq(call('set', { uplink: 'wwan', enabled: true, limit_mb: 0, reset_day: 1 })[1].error.fields, { limit_mb: 'out-of-range' });
	eq(call('lift', { uplink: 'wwan', lifted: true })[1].error.kind, 'not-found');
	eq(call('lift', { uplink: 'x; reboot', lifted: true })[1].error.kind, 'invalid');
	eq(global.FAKE.commits, null);
});

/* ── notifications ───────────────────────────────────────────────────── */

test('notification texts, and lists of events saved before #363', () => {
	const it = { event: 'allowance', kind: 'warn', ts: T0, p: { iface: 'My 4G', used: 40500000000, limit: 50 * GB, reset: at(2026, 12, 14, 23), cut: false } };

	eq(N.compose(it, { lang: 'en', tz: PARIS }).title, 'Data allowance: 81% used');
	eq(N.compose(it, { lang: 'en', tz: PARIS }).body, 'My 4G has used 40.5 GB of 50.0 GB. The count starts again on 2026-12-15.');
	it.kind = 'full';
	it.p.cut = true;
	ok(index(N.compose(it, { lang: 'fr', tz: PARIS }).body, 'jusqu’au 15/12/2026') > 0);

	const on = (main) => N.config({ main }).events.allowance;

	eq([on({}), on({ events: ['internet'] }), on({ events: ['none'] }), on({ events: ['internet'], events_known: N.EVENTS }), on({ events: ['allowance'], events_known: N.EVENTS })],
		[true, true, false, false, true]);
});

done();
