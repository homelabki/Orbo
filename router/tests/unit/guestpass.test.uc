// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Guest access that ends by itself (#359): passwords, the weekend, the time served across reboots and wrong
// clocks, the ops (router/lib/orbo/guestpass.uc), the plugin (router/ucode/orbo-guestpass.uc) and the cron
// job (router/libexec/orbo-guestpass) on a fake router.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as G from 'orbo.guestpass';
import * as S from 'orbo.wifisync';
import * as U from 'orbo.uciops';
import { parse_tz, gmtoff } from 'orbo.parental';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const here = sourcepath(0, true);
const copy = (v) => json(sprintf('%J', v));

function named(cfg) {
	const out = copy(cfg);

	for (let c, secs in out) {
		let i = 0;

		for (let n, s in secs) {
			s['.name'] = n;
			s['.index'] = i++;
		}
	}

	return out;
}

const OLD = 'sunny-guest-2026';
const ap = (device, network, ssid, more) => ({ '.type': 'wifi-iface', device, mode: 'ap', network, ssid, encryption: 'sae-mixed', key: OLD, ...(more ?? {}) });
const CFG = named({
	wireless: {
		radio0: { '.type': 'wifi-device', band: '2g' },
		radio1: { '.type': 'wifi-device', band: '5g' },
		lan_2g: ap('radio0', 'lan', 'Orbo-Home', { key: 'maple-harbor-7319' }),
		guest_2g: ap('radio0', 'guest', 'Orbo-Guest'),
		guest_5g: ap('radio1', 'guest', 'Orbo-Guest'),
	},
	orbo: { main: { '.type': 'orbo' } },
	system: { sys: { '.type': 'system', timezone: 'CET-1CEST,M3.5.0,M10.5.0/3' } },
});

/** The config once `ops` are applied. */
function applied(cfg, ops) {
	const out = copy(cfg);

	for (let op in ops) {
		const secs = out[op.config], n = op.section ?? op.name;

		secs[n] ??= { '.type': op.type, '.name': n, '.index': 99 };

		for (let k, v in op.values)
			if (v === '') delete secs[n][k]; else secs[n][k] = v;
	}

	return out;
}

function started(cfg, p, key) {
	const b = U.builder(cfg);

	G.start_ops(b, p, key ?? 'aaaa-bbbb-cccc');

	return applied(cfg, b.ops());
}

function ended(cfg, key) {
	const b = U.builder(cfg);

	G.end_ops(b, key ?? 'dddd-eeee-ffff');

	return applied(cfg, b.ops());
}

const P4 = { id: '0011223344556677', seconds: 14400, end: 'off' };
const guest = (cfg) => map(['guest_2g', 'guest_5g'], (n) => [cfg.wireless[n].key, cfg.wireless[n].disabled]);

/* ── pure ────────────────────────────────────────────────────────────── */

test('password: evenly drawn, none out of too few bytes', () => {
	const bytes = (...l) => join('', map(l, (c) => chr(c)));

	eq(G.password(bytes(0, 1, 2, 3, 30, 31, 247, 248, 255, 4, 5, 6, 7, 8)), 'abcd-9a9e-fghj');
	eq(G.password(bytes(0, 1, 2, 3)), null);
	eq(G.password(null), null);
	eq(G.password(bytes(255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255)), null);
});

test('weekend: midnight after Sunday, local time, across a time change', () => {
	const tz = parse_tz('CET-1CEST,M3.5.0,M10.5.0/3'), at = (t) => G.weekend_end(t, (x) => gmtoff(tz, x));

	// Friday 2026-12-25 12:00 CET → Monday 2026-12-28 00:00 CET
	eq(at(1798196400), 1798412400);
	eq(at(1798412400 - 60), 1798412400, 'Sunday 23:59');
	eq(at(1798412400), 1798412400 + 7 * 86400, 'Monday 00:00');
	// Saturday 2026-10-24 12:00 CEST → Monday 2026-10-26 00:00 CET (one hour more)
	eq(at(1792836000), 1792969200);
	eq(G.weekend_end(1798412400 + 3600, () => 0), 1798412400 + 3600 + 7 * 86400, 'UTC');
});

test('start: opens every band, secures an open network, turns a radio on only when none is', () => {
	const c = started(CFG, P4);

	eq(guest(c), [['aaaa-bbbb-cccc', null], ['aaaa-bbbb-cccc', null]]);
	eq(c.wireless.lan_2g, CFG.wireless.lan_2g);
	eq(G.pass_of(c), { id: P4.id, iface: 'guest_2g guest_5g', end: 'off', seconds: 14400 });

	const o = copy(CFG);

	o.wireless.guest_2g.disabled = o.wireless.guest_5g.disabled = '1';
	o.wireless.guest_2g.encryption = 'none';
	delete o.wireless.guest_2g.key;
	o.wireless.radio1.disabled = '1';

	const c2 = started(o, P4);

	eq([c2.wireless.guest_2g.encryption, c2.wireless.guest_2g.disabled, c2.wireless.radio1.disabled], ['sae-mixed', null, '1']);
	o.wireless.radio0.disabled = '1';

	const c3 = started(o, P4);

	eq([c3.wireless.radio0.disabled, c3.wireless.radio1.disabled], [null, null]);
});

test('start: refusals', () => {
	const e = (cfg, a, s, f) => G.start_errors(cfg, a, s ?? true, f ?? false);

	eq(e(CFG, { hours: 4, end: 'off' }), null);
	eq(e(CFG, { hours: 4, end: 'off' }, false), null, 'hours need no clock');
	eq(e(CFG, { weekend: true, end: 'password' }, false), { duration: 'clock' });
	eq(e(CFG, { end: 'x' }), { duration: 'required', end: 'bad-value' });
	eq(e(CFG, { hours: 169, end: 'off' }), { duration: 'out-of-range' });
	eq(e(CFG, { hours: 4, end: 'off' }, true, true), { role: 'not-allowed' });
	eq(e({ wireless: {} }, { hours: 4, end: 'off' }), { guest: 'not-found' });

	const x = copy(CFG);

	x.wireless.guest_5g.encryption = 'wpa2';
	eq(e(x, { hours: 4, end: 'off' }), { guest: 'unsupported' });
});

test('end: a new password either way, off if chosen, a band added since too; the mark until somebody turns it on', () => {
	const c = started(CFG, P4);

	c.wireless.guest_6g = { ...ap('radio2', 'guest', 'Orbo-Guest'), '.name': 'guest_6g', '.index': 9 };

	const off = ended(c);

	eq(guest(off), [['dddd-eeee-ffff', '1'], ['dddd-eeee-ffff', '1']]);
	eq(off.wireless.guest_6g.key, 'dddd-eeee-ffff');
	eq(off.wireless.lan_2g, CFG.wireless.lan_2g);
	eq([G.pass_of(off), G.stays_off(off), G.mark_done(off)], [null, true, false]);

	delete off.wireless.guest_2g.disabled;
	eq([G.stays_off(off), G.mark_done(off)], [false, true]);

	const on = ended(started(CFG, { ...P4, end: 'password' }));

	eq(guest(on), [['dddd-eeee-ffff', null], ['dddd-eeee-ffff', null]]);
	eq([G.pass_of(on), G.stays_off(on), on.orbo.guest_pass.off], [null, false, null]);
	eq(started(off, P4).orbo.guest_pass.off, null, 'another pass clears the mark');
});

const PASS = { id: 'x', seconds: 14400 };
const env = (boot, mono, now, synced) => ({ boot, mono, now, synced: !!synced });

test('time: a wrong clock is not read, in the past or in the future', () => {
	const p = { ...PASS, until: 1800014400 };
	let st = G.advance(null, p, env('a', 5000, 1800000000, true))[0];

	eq(G.left(p, st, env('a', 5000, 1800000000, true)), 14400);

	// Reboot after 1 h; the clock says ten years later, then ten years ago.
	for (let now in [2100000000, 1400000000]) {
		const e = env('b', 60, now), r = G.advance({ ...st, served: 3600 }, p, e);

		eq(G.left(p, r[0], e), 14400 - 3660);
		ok(r[1], 'saved at the first run after a boot');
	}

	// The clock is right again: the end planned at the start.
	const e = env('b', 120, 1800014000, true);

	eq(G.left(p, G.advance({ ...st, served: 3600 }, p, e)[0], e), 400);
});

test('time: made with a wrong clock, the end is set once the clock is right', () => {
	let st = G.advance(null, PASS, env('a', 100, 1000))[0];

	eq(st.until, null);

	const e = env('a', 700, 1800000000, true), r = G.advance(st, PASS, e);

	eq([r[0].until, r[1], G.left(PASS, r[0], e)], [1800000000 + 13800, true, 13800]);

	// Off for a day, then the clock is right: over.
	const e2 = env('b', 60, 1800086400, true);

	eq(G.left(PASS, G.advance(r[0], PASS, e2)[0], e2), 0);
});

test('time: never right, restarting all the time: counts at least half of the time it is on, never more', () => {
	for (let boot_length in [70, 600, 5000, 40000]) {
		let st = null, on = 0, shown = 0;

		for (let b = 0; b < 2000 && !shown; b++) {
			for (let m = 45; m < boot_length; m += 60) {
				const e = env(`b${b}`, m, 1000), r = G.advance(st, PASS, e);

				if (r[1])
					st = r[0];

				if (G.left(PASS, r[0], e) == 0) {
					shown = on + m;
					break;
				}
			}

			on += boot_length;
		}

		ok(shown >= 14400, `not early (${boot_length}): ${shown}`);
		ok(shown <= 2 * 14400 + 1860, `not for ever (${boot_length}): ${shown}`);
	}
});

test('time: few writes to flash', () => {
	let st = null, n = 0;

	for (let m = 45; m < 86400; m += 60) {
		const r = G.advance(st, { id: 'x', seconds: 86400 }, env('a', m, 1800000000 + m, true));

		if (r[1]) {
			st = r[0];
			n++;
		}
	}

	ok(n <= 56, `${n} writes a day`);
});

test('a damaged pass ends, a damaged state starts over', () => {
	const c = started(CFG, P4);

	c.orbo.guest_pass.seconds = 'forever';
	eq(G.pass_of(c).seconds, 0);
	c.orbo.guest_pass.seconds = '99999999';
	eq(G.pass_of(c).seconds, 0);
	eq(G.advance({ id: 'x', served: 'a' }, PASS, env('a', 60, 0))[0].served, 0);
});

test('access points that follow (#354) get the password of the pass, then its end', () => {
	const follow = (main, mine) => {
		const b = U.builder(mine);

		S.sync_ops(b, S.settings_of(main), {});

		return applied(mine, b.ops());
	};
	const mine = copy(CFG);

	mine.orbo.mesh = { '.type': 'mesh', '.name': 'mesh', role: 'ap', side: ['guest'] };

	const c = started(CFG, P4), f = follow(c, mine);

	eq(guest(f), [['aaaa-bbbb-cccc', null], ['aaaa-bbbb-cccc', null]]);
	eq(map(guest(follow(ended(c), f)), (g) => g[1]), ['1', '1']);
	eq(guest(follow(ended(started(CFG, { ...P4, end: 'password' })), f)), [['dddd-eeee-ffff', null], ['dddd-eeee-ffff', null]]);
});

/* ── the plugin and the job on a fake router ─────────────────────────── */

let mono = 1000, seed = 0;

global.sleep = (ms) => { mono += ms / 1000; global.FAKE.wall += ms / 1000; return true; };
global.clock = () => [int(mono), 0];
global.time = () => int(global.FAKE.wall);
global.ORBO_GUESTPASS_TEST = true;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };

function random() {
	let s = '';

	seed++;

	for (let i = 0; i < 80; i++)
		s += chr((i * 37 + seed * 11) % 248);

	global.FAKE.files['/dev/urandom'] = s;
}

function router(cfg) {
	const F = make();

	global.FAKE = F;
	F.uciconf = copy(cfg ?? CFG);
	F.dirs = {};
	F.system = [];
	F.log_ops = [];
	F.wall = 1800000000;
	F.files['/proc/sys/kernel/random/boot_id'] = "boot-1\n";
	F.files['/var/run/orbo/clock-synced'] = '';
	F.sessions = {};
	F.checks = [{ id: 'lan', status: 'ok' }];
	F.deferred = {
		'orbo.apply': (method, args, cb) => { F.staged = args; cb(0, { state: 'staged' }); },
	};
	F.call = (object, method, args) => {
		switch (`${object} ${method}`) {
		case 'session create': return { ubus_rpc_session: 'job' };
		case 'session grant': case 'session destroy': return {};
		case 'session list': return F.sessions[args.ubus_rpc_session];
		case 'orbo.apply stage':
			if (F.confirming)
				return null;

			F.job = args;
			return { state: 'staged' };
		case 'orbo.apply apply':
			F.before = copy(F.uciconf);
			F.uciconf = applied(F.uciconf, F.job.ops);
			F.t0 = mono;
			return { state: 'confirming' };
		case 'orbo.apply status':
			return F.t0 ? { state: 'confirming', seconds_left: 60 - (mono - F.t0), checks: F.checks } : { state: F.confirming ? 'confirming' : 'idle' };
		case 'orbo.apply keep': F.t0 = null; F.kept = (F.kept ?? 0) + 1; return { state: 'idle' };
		case 'orbo.apply revert': F.t0 = null; F.uciconf = F.before; F.reverted = (F.reverted ?? 0) + 1; return { state: 'idle' };
		}

		die(`unexpected ${object} ${method}`);
	};

	seed = 0;
	random();

	return F;
}

router();

const api = loadfile(here + '/../../ucode/orbo-guestpass.uc')()['orbo.guestpass'];
const job = loadfile(here + '/../../libexec/orbo-guestpass')();

function call(method, args) {
	const F = global.FAKE, out = [];

	F.committed = F.uciconf;
	api[method].call({ args: { ubus_rpc_session: 'me', ...(args ?? {}) }, reply: (d, c) => push(out, [c ?? 0, d]), defer: () => 'deferred' });
	F.flush();

	return out[0];
}

/** start, applied and kept. */
function make_pass(args) {
	const r = call('start', args);

	eq(r[0], 0, sprintf('%J', r[1]));
	global.FAKE.uciconf = applied(global.FAKE.uciconf, global.FAKE.staged.ops);
	random();
}

function minutes(n) {
	for (let i = 0; i < n; i++) {
		job.tick(false);
		mono += 60;
		global.FAKE.wall += 60;
	}
}

function reboot(wall) {
	const F = global.FAKE;

	mono = 40;
	F.wall = wall;
	F.dirs = {};
	F.files['/proc/sys/kernel/random/boot_id'] = `boot-${++seed + 1}\n`;

	for (let f in keys(F.files))
		if (index(f, '/var/') == 0)
			delete F.files[f];
}

test('start: staged with the caller\'s session, no password in the answer or the label', () => {
	const F = router();
	const r = call('start', { hours: 4, end: 'off' });

	eq(r, [0, { state: 'staged' }]);
	eq([F.staged.ubus_rpc_session, F.staged.label], ['me', 'Guest access for 4 h']);

	const set = filter(F.staged.ops, (o) => o.section == 'guest_2g')[0].values;

	ok(match(set.key, /^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/), set.key);
	eq(filter(F.staged.ops, (o) => o.name == 'guest_pass')[0].values.until, '1800014400');
	eq(call('status')[1], { ready: true, clock: true }, 'not before it is applied');
	eq(call('start', { hours: 0, weekend: false, end: '' })[1].error.fields, { duration: 'required', end: 'bad-value' });
	eq(call('end')[1].error.kind, 'not-found');

	make_pass({ hours: 4, end: 'off' });

	const s = call('status')[1];

	eq(s.pass, { state: 'active', ssid: 'Orbo-Guest', section: 'guest_2g', end: 'off', left: 14400 });
	ok(index(sprintf('%J', s), F.uciconf.wireless.guest_2g.key) < 0);
});

test('tick: ends on time, once, off with a new password', () => {
	const F = router();

	make_pass({ hours: 1, end: 'off' });

	const key = F.uciconf.wireless.guest_2g.key;

	minutes(60);
	eq([F.kept, F.uciconf.wireless.guest_2g.disabled], [null, null]);
	minutes(2);
	eq([F.kept, F.uciconf.wireless.guest_2g.disabled], [1, '1']);
	ok(F.uciconf.wireless.guest_2g.key != key && F.uciconf.wireless.guest_2g.key != OLD);
	eq(F.job.label, 'Guest access ended');
	eq([F.files[G.STATE], F.files[G.RUN], call('status')[1].pass], [null, null, null]);
	minutes(5);
	eq(F.kept, 1);

	// Somebody turns it on again: the mark goes, the Wi-Fi stays.
	ok(G.stays_off(F.uciconf));
	delete F.uciconf.wireless.guest_2g.disabled;
	minutes(1);
	eq([F.uciconf.orbo.guest_pass.off, F.commits], [null, ['orbo']]);
});

test('tick: a reboot with a clock in the future, then one in the past', () => {
	const F = router();

	make_pass({ hours: 4, end: 'password' });
	minutes(60);
	reboot(2100000000);
	minutes(5);
	eq(F.kept, null, 'not early');
	reboot(1400000000);
	minutes(4 * 60);
	eq(F.kept, 1, 'and not for ever');
	eq(F.uciconf.wireless.guest_2g.disabled, null);
});

test('tick: over while the router was off: ended once ntpd sets the clock', () => {
	const F = router();

	make_pass({ hours: 4, end: 'off' });
	minutes(10);
	reboot(1800000700);
	minutes(2);
	eq(F.kept, null);
	F.wall = 1800090000;
	F.files['/var/state/dnsmasqsec'] = '';
	minutes(1);
	eq(F.kept, 1);
});

test('tick: waits for a change that waits for Keep, then ends', () => {
	const F = router();

	make_pass({ hours: 1, end: 'off' });
	F.confirming = true;
	minutes(65);
	eq([F.kept, call('status')[1].pass.state, call('status')[1].pass.wait], [null, 'ending', 'busy']);
	F.confirming = false;
	minutes(1);
	eq(F.kept, 1);
});

test('tick: waits 15 minutes for staged Wi-Fi changes of an open session only', () => {
	const F = router();

	make_pass({ hours: 1, end: 'off' });
	F.files['/var/run/orbo/apply.json'] = sprintf('%J', { labels: { me: { 'wireless.lan_2g': 'x' } } });
	F.sessions.me = { ubus_rpc_session: 'me' };
	minutes(65);
	eq([F.kept, call('status')[1].pass.wait], [null, 'staged']);
	minutes(15);
	eq(F.kept, 1);

	for (let labels in [{ gone: { 'wireless.lan_2g': 'x' } }, { me: { 'network.lan': 'x' } }]) {
		const F2 = router();

		make_pass({ hours: 1, end: 'off' });
		F2.files['/var/run/orbo/apply.json'] = sprintf('%J', { labels });
		F2.sessions.me = {};
		minutes(62);
		eq(F2.kept, 1);
	}
});

test('tick: undone when a check fails, tried again later and later', () => {
	const F = router();

	make_pass({ hours: 1, end: 'off' });
	F.checks = [{ id: 'lan', status: 'fail' }];
	minutes(63);
	eq([F.reverted, F.uciconf.wireless.guest_2g.disabled, call('status')[1].pass.wait], [1, null, 'failed']);
	minutes(6);
	eq(F.reverted, 2);
	minutes(20);
	eq(F.reverted, 2);
	F.checks = [];
	minutes(15);
	eq(F.kept, 1);
});

test('end now: in the background, at once, kept across a power cut', () => {
	const F = router();

	make_pass({ hours: 4, end: 'off' });
	minutes(3);

	const r = call('end');

	eq([r[1].pass.state, r[1].pass.left], ['ending', 0]);
	eq(F.system, ['/usr/libexec/orbo-guestpass tick now </dev/null >/dev/null 2>&1 &']);

	reboot(1400000000);
	F.files['/var/run/orbo/apply.json'] = sprintf('%J', { labels: { me: { 'wireless.lan_2g': 'x' } } });
	F.sessions.me = { ubus_rpc_session: 'me' };
	minutes(1);
	eq([F.kept, F.files[G.END]], [1, null]);
});

test('tick: rolled back start leaves nothing', () => {
	const F = router();
	const before = copy(F.uciconf);

	make_pass({ hours: 4, end: 'off' });
	minutes(1);
	ok(F.files[G.STATE] != null);
	F.uciconf = before;
	minutes(1);
	eq([F.files[G.STATE], F.kept], [null, null]);
});

done();
