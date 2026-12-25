// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Wi-Fi schedules (#360): the decisions (router/lib/orbo/wifischedule.uc), then the plugin
// (router/ucode/orbo-wifischedule.uc) and the cron job (router/libexec/orbo-wifischedule) on a fake router.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as S from 'orbo.wifischedule';
import * as W from 'orbo.wifisync';
import * as P from 'orbo.parental';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const here = sourcepath(0, true);
const copy = (v) => json(sprintf('%J', v));
const PARIS = 'CET-1CEST,M3.5.0,M10.5.0/3';
const TZ = P.parse_tz(PARIS);

/** Unix time of a wall clock time in Paris. */
function paris(y, m, d, hh, mm) {
	const t = P.days_from_civil(y, m, d) * 86400 + hh * 3600 + (mm ?? 0) * 60;

	return t - P.gmtoff(TZ, t - 3600);
}

const ap = (device, network, ssid, more) => ({ '.type': 'wifi-iface', device, mode: 'ap', network, ssid, ...(more ?? {}) });

/** Home on two bands, Guest, a mesh link on the 5 GHz radio. Guest is off 22:00–07:00 every night. */
function config(more) {
	const cfg = {
		system: { sys: { '.type': 'system', timezone: PARIS } },
		wireless: {
			radio0: { '.type': 'wifi-device', band: '2g' },
			radio1: { '.type': 'wifi-device', band: '5g' },
			lan_2g: ap('radio0', 'lan', 'Home'),
			lan_5g: ap('radio1', 'lan', 'Home'),
			guest_2g: ap('radio0', 'guest', 'Guest'),
			guest_5g: ap('radio1', 'guest', 'Guest'),
			orbo_mesh: { '.type': 'wifi-iface', device: 'radio1', mode: 'mesh', network: 'lan', mesh_id: 'm' },
		},
		orbo: { night: { '.type': S.TYPE, iface: ['guest_2g'], day: P.DAYS, start: '22:00', stop: '07:00' } },
	};

	for (let c, secs in more ?? {})
		for (let n, s in secs)
			if (s == null) delete cfg[c][n]; else cfg[c][n] = { ...(cfg[c][n] ?? {}), ...s };

	for (let c in keys(cfg)) {
		let i = 0;

		for (let n, s in cfg[c])
			s['.name'] = n, s['.index'] = i++;
	}

	return cfg;
}

const NIGHT = paris(2026, 12, 9, 23), DAY = paris(2026, 12, 9, 12), MORNING = paris(2026, 12, 10, 7);
const at = (now, more) => ({ now, tz: TZ, clock: true, uptime: 9999, ...(more ?? {}) });
const HELD = { off: { guest_2g: 1, guest_5g: 1 }, skip: {} };
const OFF = { wireless: { guest_2g: { disabled: '1' }, guest_5g: { disabled: '1' } } };

test('plan: off at the start on every band, on again at the end, nothing in between', () => {
	let p = S.plan(config(), null, at(NIGHT));

	eq(p.set, { guest_2g: '1', guest_5g: '1' }, 'the access point not named too, never the mesh link or a radio');
	eq(p.state, HELD);
	eq(S.label_of(p), 'Wi-Fi schedule: Guest off');
	eq(S.plan(config(), null, at(DAY)).set, {});
	eq(S.plan(config(OFF), HELD, at(NIGHT)).set, {});
	eq(S.plan(config(OFF), HELD, at(MORNING - 1)).set, {});
	p = S.plan(config(OFF), HELD, at(MORNING));
	eq(p.set, { guest_2g: '', guest_5g: '' });
	eq(p.state, HELD, 'still held until the change is kept');
	eq(S.settle(config(), p.state, p.set), { off: {}, skip: {} });
	eq(S.settle(config(OFF), p.state, p.set), HELD, 'undone: tried again');
});

test('plan: a network turned off by hand stays off', () => {
	eq(S.plan(config(OFF), null, at(NIGHT)), { set: {}, state: { off: {}, skip: {} }, networks: [] });
	eq(S.plan(config(OFF), null, at(MORNING)).set, {});

	const one = S.plan(config({ wireless: { guest_5g: { disabled: '1' } } }), null, at(NIGHT));

	eq([one.set, one.state.off], [{ guest_2g: '1' }, { guest_2g: 1 }], 'one band off by hand is not turned on in the morning');
});

test('plan: turned on by hand at night stays on until the off time ends; then off by hand stays off', () => {
	let p = S.plan(config(), HELD, at(NIGHT));

	eq([p.set, p.state], [{}, { off: {}, skip: { guest_2g: MORNING, guest_5g: MORNING } }]);
	eq(S.plan(config(), p.state, at(NIGHT + 3600)).set, {});
	eq(S.plan(config(OFF), p.state, at(MORNING + 60)), { set: {}, state: { off: {}, skip: {} }, networks: [] });
	eq(keys(S.plan(config(), p.state, at(NIGHT + 86400)).set), ['guest_2g', 'guest_5g'], 'the next night as usual');
});

test('plan: no clock since the start: on, after a few minutes for NTP', () => {
	eq(S.plan(config(), null, at(NIGHT, { clock: false })).set, {});
	eq(S.plan(config(OFF), HELD, at(NIGHT, { clock: false, uptime: 60 })).set, {});
	eq(S.plan(config(OFF), HELD, at(NIGHT, { clock: false, uptime: 200 })).set, { guest_2g: '', guest_5g: '' });
	eq(S.plan(config(OFF), null, at(NIGHT, { clock: false, uptime: 200 })).set, {}, 'off by hand: off');
});

test('plan: schedule removed or paused, an access point that follows, a WDS link', () => {
	const on = { guest_2g: '', guest_5g: '' };

	eq(S.plan(config({ ...OFF, orbo: { night: null } }), HELD, at(NIGHT)).set, on);
	eq(S.plan(config({ ...OFF, orbo: { night: { enabled: '0' } } }), HELD, at(NIGHT)).set, on);

	const ap_role = { orbo: { mesh: { '.type': 'mesh', role: 'ap' } } };

	eq(S.plan(config(ap_role), null, at(NIGHT)).set, {});
	eq(S.plan(config({ ...OFF, ...ap_role }), HELD, at(NIGHT)).set, on, 'the main router decides from now on');
	eq(S.plan(config({ wireless: { guest_5g: { wds: '1' } } }), null, at(NIGHT)).set, {}, 'the backhaul is never turned off');
	eq(S.plan(config({ wireless: { guest_2g: null, guest_5g: null } }), { off: HELD.off, skip: { guest_2g: NIGHT + 60 } }, at(NIGHT)).state, { off: {}, skip: {} }, 'network gone');
});

const pass = (v) => ({ '.type': 'guest_pass', ...v });
const RUNNING = { orbo: { guest_pass: pass({ id: 'p1', iface: 'guest_2g guest_5g', seconds: '14400', end: 'password' }) } };
const EXPIRED = { orbo: { guest_pass: pass({ off: '1' }) } };

test('guest access (#359): a guest Wi-Fi off since a pass expired is not turned on by a schedule', () => {
	let p = S.plan(config({ ...OFF, ...EXPIRED }), HELD, at(MORNING));

	eq([p.set, p.state.off], [{}, {}]);
	eq(S.plan(config({ ...OFF, ...EXPIRED }), HELD, at(NIGHT)).state.off, {}, 'forgotten at once');
	eq(S.releasable(config({ ...OFF, ...EXPIRED }), HELD), []);
	eq(S.releasable(config(OFF), HELD), ['guest_2g', 'guest_5g']);
	eq(keys(S.plan(config(EXPIRED), null, at(NIGHT)).set), ['guest_2g', 'guest_5g'], 'on again by a person: the schedule applies');

	const home = { lan_2g: { disabled: '1' }, lan_5g: { disabled: '1' } };
	p = S.plan(config({ wireless: { ...OFF.wireless, ...home }, ...EXPIRED }), { off: { lan_2g: 1, lan_5g: 1, guest_2g: 1 }, skip: {} }, at(MORNING));
	eq(p.set, { lan_2g: '', lan_5g: '' }, 'another network is');
});

test('guest access (#359): a running pass stays on, the schedule applies again when it ends', () => {
	eq(S.plan(config(RUNNING), null, at(NIGHT)).set, {});

	// Made during the off time: on for the pass, not until the morning.
	const p = S.plan(config(RUNNING), HELD, at(NIGHT));

	eq([p.set, p.state], [{}, { off: {}, skip: {} }]);
	eq(keys(S.plan(config(), p.state, at(NIGHT + 3600)).set), ['guest_2g', 'guest_5g']);
	eq(S.plan(config({ ...OFF, ...RUNNING }), HELD, at(NIGHT)).set, { guest_2g: '', guest_5g: '' }, 'off between staging and applying the pass');
	eq(S.view(config(RUNNING), null, null, at(NIGHT)).networks[0].pass, true);

	const both = config({ orbo: { ...RUNNING.orbo, home: { '.type': S.TYPE, iface: ['lan_2g'], day: P.DAYS, start: '22:00', stop: '07:00' } } });

	eq(keys(S.plan(both, null, at(NIGHT)).set), ['lan_2g', 'lan_5g'], 'the other networks follow theirs');
});

test('override: on until the off time ends, before or during it; undone; at most a day', () => {
	const eve = paris(2026, 12, 9, 21, 30);
	let p = S.plan(config(), null, at(eve, { requests: { guest_5g: 'on' } }));

	eq(p.state.skip, { guest_2g: MORNING, guest_5g: MORNING });
	eq(S.plan(config(), p.state, at(NIGHT)).set, {});
	eq(keys(S.plan(config(), p.state, at(NIGHT, { requests: { guest_2g: 'auto' } })).set), ['guest_2g', 'guest_5g']);

	p = S.plan(config(OFF), HELD, at(NIGHT, { requests: { guest_2g: 'on' } }));
	eq([p.set, p.state.skip], [{ guest_2g: '', guest_5g: '' }, { guest_2g: MORNING, guest_5g: MORNING }]);

	const weekend = config({ orbo: { night: { day: ['fri', 'sat', 'sun'], start: '00:00', stop: '00:00' } } });
	const fri = paris(2026, 12, 11, 10);

	eq(S.plan(weekend, null, at(fri, { requests: { guest_2g: 'on' } })).state.skip.guest_2g, fri + 86400);
	eq(S.when(S.schedules(weekend), paris(2026, 12, 8, 10), TZ).skip, null, 'nothing to skip within a day');
});

test('times follow the wall clock across a DST change', () => {
	// Clocks go back on 25 October 2026 at 03:00: that night is an hour longer.
	const w = S.when(S.schedules(config()), paris(2026, 10, 24, 23), TZ);

	eq(w.end - paris(2026, 10, 24, 23), 9 * 3600);
	eq(S.when(S.schedules(config()), w.end - 1, TZ).active, true);
	eq(S.when(S.schedules(config()), w.end, TZ).active, false);
});

test('schedules: invalid ones are dropped', () => {
	const bad = (v) => length(S.schedules(config({ orbo: { night: v } })));

	eq([bad({}), bad({ start: '25:00' }), bad({ day: 'x' }), bad({ iface: '' })], [1, 0, 0, 0]);
});

/* ── plugin and job ──────────────────────────────────────────────────── */

let mono = 1000;

global.sleep = (ms) => { mono += ms / 1000; return true; };
global.clock = () => [int(mono), 0];
global.time = () => global.FAKE.wall;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };
global.ORBO_WIFISCHEDULE_TEST = true;

function router(cfg, now) {
	const F = global.FAKE = make();

	F.uciconf = cfg;
	F.wall = now;
	F.dirs = {};
	F.system = [];
	F.applied = [];
	F.files['/var/run/orbo/clock'] = '';
	F.call = (object, method, args) => {
		F.error = null;

		switch (`${object} ${method}`) {
		case 'uci confirm': F.error = F.waiting ? 6 : 5; return null;
		case 'session create': return { ubus_rpc_session: 'sid' };
		case 'session grant': case 'session destroy': return {};
		case 'orbo.apply stage': F.staged = args; return {};
		case 'orbo.apply apply':
			F.apply_args = args;
			F.before = copy(F.uciconf.wireless);
			F.saved = F.files[S.FILE];
			push(F.applied, F.staged.label);

			for (let op in F.staged.ops)
				if (op.values.disabled == '') delete F.uciconf.wireless[op.section].disabled;
				else F.uciconf.wireless[op.section].disabled = op.values.disabled;

			return {};
		case 'orbo.apply status': return { state: 'confirming', seconds_left: 50, checks: [{ id: 'lan', status: F.broken ? 'fail' : 'ok' }] };
		case 'orbo.apply keep': return {};
		case 'orbo.apply revert': F.uciconf.wireless = F.before; return {};
		}

		die(`unexpected ${object} ${method}`);
	};

	return F;
}

router(config(), NIGHT);

const job = loadfile(here + '/../../libexec/orbo-wifischedule')();
const api = loadfile(here + '/../../ucode/orbo-wifischedule.uc')()['orbo.wifischedule'];
const is_off = (F) => F.uciconf.wireless.guest_2g.disabled == '1' && F.uciconf.wireless.guest_5g.disabled == '1';
const state = (F) => json(F.files[S.FILE] ?? 'null');

function call(method, args) {
	let code = 0;
	const r = api[method].call({ args: args ?? {}, reply: (d, c) => { code = c; } });

	return code || r;
}

test('job: a night, without a flash write when nothing changes', () => {
	const F = router(config(), NIGHT);

	job.tick();
	ok(is_off(F));
	eq([F.applied, state(F), json(F.saved)], [['Wi-Fi schedule: Guest off'], HELD, HELD], 'held before the change');
	eq([F.apply_args.timeout, F.apply_args.routine], [60, true], 'no backup copy each time');
	F.files[S.FILE] = `${F.files[S.FILE]} `;
	job.tick();
	eq([length(F.applied), substr(F.files[S.FILE], -1)], [1, ' ']);
	F.wall = MORNING;
	job.tick();
	eq([F.applied[1], is_off(F), state(F)], ['Wi-Fi schedule: Guest on', false, { off: {}, skip: {} }]);
	ok(!F.dirs['/var/run/orbo/wifischedule.lock'], 'unlocked');
});

test('job: waits while another change may be undone, tries again later after a failure', () => {
	const F = router(config(), NIGHT);

	F.waiting = true;
	job.tick();
	eq([length(F.applied), F.files[S.FILE]], [0, null]);

	F.waiting = false;
	F.broken = true;
	job.tick();
	eq([length(F.applied), is_off(F), state(F).off, call('status').failed], [1, false, {}, true]);
	F.broken = false;
	job.tick();
	eq(length(F.applied), 1, 'not at once');
	mono += 700;
	job.tick();
	eq([length(F.applied), is_off(F), call('status').failed], [2, true, null]);
});

test('job: nothing without a schedule', () => {
	const F = router(config({ orbo: { night: null } }), NIGHT);

	F.call = () => die('no call expected');
	eq([job.tick(), F.dirs], [0, {}]);
});

test('release: only what the schedule turned off', () => {
	const F = router(config({ wireless: { lan_2g: { disabled: '1' } } }), NIGHT);

	job.tick();
	job.release();
	eq([is_off(F), F.uciconf.wireless.lan_2g.disabled, F.commits, F.files[S.FILE]], [false, '1', ['wireless'], null]);
});

test('status and override', () => {
	const F = router(config(), NIGHT);

	job.tick();

	const n = call('status').networks[0];

	eq([n.ssid, n.off, n.active, n.end, n.skip, n.busy], ['Guest', true, true, MORNING, MORNING, false]);
	eq(call('override', { iface: 'guest_5g', on: true }).networks[0].busy, true);
	eq(F.system, ['/usr/libexec/orbo-wifischedule tick now </dev/null >/dev/null 2>&1 &']);
	job.tick(true);
	eq([is_off(F), call('status').networks[0].skipped, call('status').networks[0].busy], [false, MORNING, false]);
	call('override', { iface: 'guest_5g', on: false });
	job.tick(true);
	ok(is_off(F), 'the schedule again');
	eq([call('override', { iface: 'lan_2g', on: true }), call('override', { on: true })], [4, 4]);

	F.uciconf.orbo.mesh = { '.type': 'mesh', role: 'satellite' };
	eq([call('override', { iface: 'guest_2g', on: true }), call('status').follower], [2, true]);
});

test('access points that follow (#354) get the network as off, their mesh link is not in what is sent', () => {
	const cfg = config({ wireless: { guest_2g: { key: 'password', encryption: 'psk2' }, guest_5g: { key: 'password', encryption: 'psk2' } } });

	eq(W.settings_of(cfg).n.guest['2g'].on, true);

	const F = router(cfg, NIGHT);

	job.tick();
	eq([W.settings_of(F.uciconf).n.guest['2g'].on, W.settings_of(F.uciconf).n.guest['5g'].on, W.settings_of(F.uciconf).n.lan['2g'].on], [false, false, true]);
});

done();
