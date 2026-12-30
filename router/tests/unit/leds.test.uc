// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The device's lights (#400): router/lib/orbo/leds.uc, then the plugin (router/ucode/orbo-leds.uc) and the job
// (router/libexec/orbo-leds) on a fake /sys/class/leds that behaves like the kernel's LED class.

'use strict';

import { test, eq, ok, done } from 't';
import * as L from 'orbo.leds';
import * as P from 'orbo.parental';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const here = sourcepath(0, true);
const PARIS = 'CET-1CEST,M3.5.0,M10.5.0/3';
const TZ = P.parse_tz(PARIS);

function paris(y, m, d, hh, mm) {
	const t = P.days_from_civil(y, m, d) * 86400 + hh * 3600 + (mm ?? 0) * 60;

	return t - P.gmtoff(TZ, t - 3600);
}

const EVENING = paris(2026, 12, 30, 21), NIGHT = paris(2026, 12, 30, 23), LATE = paris(2026, 12, 31, 3), MORNING = paris(2026, 12, 31, 7);

/* ── settings and time ───────────────────────────────────────────────── */

test('settings: defaults, and nothing off by mistake', () => {
	eq(L.settings(null), { mode: 'on', start: '22:00', stop: '07:00' });
	eq(L.settings({ mode: 'schedule', start: '23:30', stop: '06:15' }), { mode: 'schedule', start: '23:30', stop: '06:15' });
	eq(L.settings({ mode: 'dim', start: '25:00' }), { mode: 'on', start: '22:00', stop: '07:00' });
	eq(L.settings({ mode: 'schedule', start: '08:00', stop: '08:00' }).mode, 'on');
});

test('issues', () => {
	eq(L.issues({ mode: 'off', start: '', stop: '' }), {});
	eq(L.issues({ mode: 'schedule', start: '22:00', stop: '07:00' }), {});
	eq(L.issues({ mode: 'schedule', start: '22:00', stop: '22:00' }), { stop: 'bad-value' });
	eq(L.issues({ mode: 'schedule', start: '24:00', stop: '' }), { start: 'bad-value', stop: 'bad-value' });
	eq(L.issues({}), { mode: 'bad-value' });
});

test('at_night: across midnight, within a day, time zone', () => {
	const at = (a, b, now) => L.at_night({ start: a, stop: b }, now, TZ);

	eq(map([EVENING, NIGHT, LATE, MORNING - 1, MORNING], (t) => at('22:00', '07:00', t)), [false, true, true, true, false]);
	eq(map([EVENING, NIGHT, LATE, MORNING], (t) => at('01:00', '05:00', t)), [false, false, true, false]);
	eq(at('22:00', '07:00', paris(2026, 7, 1, 22)), true, 'summer time');
	eq(at('22:00', '07:00', paris(2026, 7, 1, 22) - 60), false);
});

/* ── a fake LED class ────────────────────────────────────────────────── */

const ROOT = L.SYSFS;
const TRIGGERS = ['none', 'timer', 'heartbeat', 'default-on', 'netdev', 'phy0tpt', 'usbport'];
const OPTIONS = {
	timer: { delay_on: '500', delay_off: '500' },
	heartbeat: { invert: '0' },
	netdev: { device_name: '', link: '0', link_1000: '0', tx: '0', rx: '0', interval: '50', offloaded: '0' },
	usbport: { 'ports/usb1-port1': '0', 'ports/usb1-port2': '0' },
};

let mono = 1000, F = null, slept = null, die_at = null;

global.sleep = (ms) => { mono += ms / 1000; slept?.(ms); return true; };
global.clock = () => [int(mono), 0];
global.time = () => global.FAKE.wall;
global.system = (cmd) => { push(global.FAKE.system, cmd); return 0; };
global.warn = (s) => match(s, /killed/) ? 0 : print(s);
global.ORBO_LEDS_TEST = true;

const file = (led, a) => `${ROOT}/${led}/${a}`;

function led_trigger(led, name) {
	for (let t, opts in OPTIONS)
		for (let a in keys(opts))
			delete F.files[file(led, a)];

	delete F.listings[file(led, 'ports')];
	F.files[file(led, 'trigger')] = join(' ', map(TRIGGERS, (t) => t == name ? `[${t}]` : t)) + '\n';

	for (let a, v in OPTIONS[name] ?? {})
		F.files[file(led, a)] = `${v}\n`;

	if (name == 'usbport')
		F.listings[file(led, 'ports')] = ['usb1-port1', 'usb1-port2'];

	if (!F.leds[led].stuck)
		F.files[file(led, 'brightness')] = name in ['timer', 'default-on'] ? F.files[file(led, 'max_brightness')] : '0\n';
}

/** A write as the kernel takes it: false for a path outside sysfs. */
function kernel(path, data) {
	const m = match(path, /^\/sys\/class\/leds\/([^\/]+)\/(.+)$/), v = trim(data);

	if (!m)
		return false;

	if (die_at != null && die_at-- == 0)
		die('killed');

	F.writes++;

	if (F.files[path] == null)
		return true;

	if (m[2] == 'trigger') {
		if (v in TRIGGERS)
			led_trigger(m[1], v);
	}
	else if (m[2] == 'brightness') {
		if (v == '0' && !match(F.files[file(m[1], 'trigger')], /\[none\]/))
			led_trigger(m[1], 'none');

		if (!F.leds[m[1]].stuck)
			F.files[path] = data;
	}
	// netdev: "link" and one speed exclude each other.
	else if (!(m[2] == 'link_1000' && v == '1' && trim(F.files[file(m[1], 'link')]) == '1') &&
	         !(m[2] == 'link' && v == '1' && trim(F.files[file(m[1], 'link_1000')]) == '1')) {
		F.files[path] = data;
	}

	return true;
}

/** Every sysfs file, without the brightness of the LEDs a trigger drives from moment to moment. */
function look() {
	const out = {};

	for (let p in sort(keys(F.files))) {
		const m = match(p, /^(.*)\/brightness$/);

		if (index(p, ROOT) == 0 && !(m && match(F.files[`${m[1]}/trigger`], /\[(netdev|phy0tpt|usbport|heartbeat)\]/)))
			out[substr(p, length(ROOT) + 1)] = trim(F.files[p]);
	}

	return out;
}

/** A device after its start: { led: { max?, trigger, brightness, color?, attrs?, stuck? } }. */
function boot(leds, orbo, now) {
	const flash = F?.uciconf;

	die_at = null;
	slept = null;
	F = global.FAKE = {
		files: { '/var/run/orbo/clock': '' }, listings: { [ROOT]: keys(leds) }, dirs: {}, system: [], writes: 0,
		wall: now, leds, kernel,
		uciconf: orbo == null ? flash : { system: { sys: { '.type': 'system', timezone: PARIS } }, orbo: { leds: { '.type': 'leds', ...orbo } } },
	};

	for (let led, l in leds) {
		F.files[file(led, 'max_brightness')] = `${l.max ?? 255}\n`;
		F.files[file(led, 'brightness')] = `${l.brightness}\n`;
		led_trigger(led, l.trigger);
		F.files[file(led, 'brightness')] = `${l.brightness}\n`;

		if (l.color)
			F.files[file(led, 'multi_intensity')] = `${l.color}\n`;

		for (let a, v in l.attrs ?? {})
			F.files[file(led, a)] = `${v}\n`;
	}

	F.normal = look();
}

const val = (led, a) => trim(F.files[file(led, a)] ?? '');
const trig = (led) => match(val(led, 'trigger'), /\[(.+)\]/)[1];
const dark = () => !length(filter(keys(F.leds), (n) => trig(n) != 'none' || val(n, 'brightness') != '0'));
const all_blink = () => !length(filter(keys(F.leds), (n) => trig(n) != 'timer' || val(n, 'delay_on') != '500'));
const inits = () => length(filter(F.system, (c) => index(c, '/etc/init.d/led start') == 0));

const BOARD = {
	'green:status': { trigger: 'none', brightness: 255 },
	'green:lan-1': { max: 1, trigger: 'netdev', brightness: 1, attrs: { device_name: 'lan1', link_1000: '1', tx: '1', rx: '1' } },
	'green:wlan': { trigger: 'phy0tpt', brightness: 0 },
	'blue:usb': { trigger: 'usbport', brightness: 0, attrs: { 'ports/usb1-port2': '1' } },
	'red:alarm': { trigger: 'none', brightness: 0 },
	'rgb:mood': { trigger: 'default-on', brightness: 40, color: '10 0 200' },
};

boot(BOARD, { mode: 'on' }, EVENING);

const job = loadfile(here + '/../../libexec/orbo-leds')();
const api = loadfile(here + '/../../ucode/orbo-leds.uc')()['orbo.leds'];
const state = () => json(F.files[L.STATE] ?? 'null');

function call(method, args) {
	let code = 0;
	const r = api[method].call({ args: args ?? {}, reply: (d, c) => { code = c; } });

	return code || r;
}

/* ── the job ─────────────────────────────────────────────────────────── */

test('on: nothing is touched, no work for cron', () => {
	boot(BOARD, { mode: 'on' }, NIGHT);
	job.tick();
	eq([F.writes, F.system, state()], [0, [], null]);
	eq([job.release(), F.writes], [0, 0]);
});

test('off, then on: every trigger, option, brightness and colour is back, then OpenWrt\'s own sections', () => {
	boot(BOARD, { mode: 'off' }, EVENING);
	job.tick();
	eq([dark(), val('rgb:mood', 'multi_intensity'), inits()], [true, '10 0 200', 0]);
	F.writes = 0;
	job.tick();
	eq(F.writes, 0, 'nothing written again');
	F.uciconf.orbo.leds.mode = 'on';
	job.tick();
	eq(look(), F.normal);
	eq([inits(), state()], [1, null]);
	ok(!F.dirs[L.LOCK], 'unlocked');
	eq(F.commits, null, 'no UCI write');
});

test('schedule: a night across midnight', () => {
	boot(BOARD, { mode: 'schedule', start: '22:00', stop: '07:00' }, EVENING);
	job.tick();
	eq([look(), F.writes, state()], [F.normal, 0, {}], 'cron has work');

	for (let t in [NIGHT, LATE, MORNING - 60]) {
		F.wall = t;
		job.tick();
		ok(dark());
	}

	F.wall = MORNING;
	job.tick();
	eq([look(), state()], [F.normal, {}]);
	F.writes = 0;
	job.tick();
	eq([F.writes, inits()], [0, 1]);
});

test('restart during the night: normal until the clock is set, then dark, and normal in the morning', () => {
	boot(BOARD, { mode: 'schedule', start: '22:00', stop: '07:00' }, NIGHT);
	job.tick();
	ok(dark());

	// The clock starts at an old date, perhaps in the off time.
	boot(BOARD, null, LATE - 86400 * 9);
	delete F.files['/var/run/orbo/clock'];
	job.tick();
	eq([look(), state()], [F.normal, {}]);
	F.wall = LATE;
	F.files['/var/run/orbo/clock'] = '';
	job.tick();
	ok(dark());
	F.wall = MORNING;
	job.tick();
	eq(look(), F.normal);

	boot(BOARD, { mode: 'off' }, LATE);
	delete F.files['/var/run/orbo/clock'];
	job.tick();
	ok(dark(), 'always off needs no clock');
});

test('blink: a minute, then as before', () => {
	boot(BOARD, { mode: 'on' }, EVENING);

	let during = null;

	slept = (ms) => { if (ms > 1000) during = [all_blink(), call('status').blink]; };
	job.blink();
	eq(during[0], true);
	eq([look(), state()], [F.normal, null]);
});

test('blink: a colour LED without a colour is seen, and black again afterwards', () => {
	boot({ 'rgb:x': { trigger: 'none', brightness: 0, color: '0 0 0' } }, { mode: 'on' }, EVENING);
	slept = (ms) => ms > 1000 && eq(val('rgb:x', 'multi_intensity'), '255 255 255');
	job.blink();
	eq(look(), F.normal);
});

test('blink at night: dark again, and normal in the morning', () => {
	boot(BOARD, { mode: 'schedule', start: '22:00', stop: '07:00' }, NIGHT);
	job.tick();
	slept = (ms) => ms > 1000 && ok(all_blink());
	job.blink();
	ok(dark());
	F.wall = MORNING;
	job.tick();
	eq(look(), F.normal);
});

test('blink: killed on the way, the next tick after the minute ends it; stopped; asked twice', () => {
	boot(BOARD, { mode: 'on' }, EVENING);
	slept = (ms) => { if (ms > 1000) die('killed'); };

	try { job.blink(); } catch (e) { }

	slept = null;
	mono -= 30;
	job.tick();
	ok(all_blink(), 'not before the end');
	mono += 60;
	job.tick();
	eq([look(), state()], [F.normal, null]);

	let n = 0;

	slept = (ms) => {
		if (ms < 1000 || n++)
			return;

		mono -= 40;
		job.blink();
		mono -= 30;
		eq(look(), F.normal, 'the second one ended it');
	};
	job.blink();
	eq(look(), F.normal);

	slept = (ms) => { if (ms > 1000) { mono -= 50; job.stop(); eq([look(), state()], [F.normal, null]); } };
	job.blink();
	eq(look(), F.normal);
});

test('killed in the middle of the writes: nothing of the normal state is lost', () => {
	for (let mode in ['off', 'on'])
		for (let i = 0; i < 40; i += 3) {
			boot(BOARD, { mode }, EVENING);
			slept = (ms) => { if (ms > 1000) die('killed'); };
			die_at = i;

			try { mode == 'off' ? job.tick() : job.blink(); } catch (e) { }

			// The lock of a run that really died is still there: broken by age (orbo.files).
			slept = null;
			die_at = null;
			mono += 100;
			job.tick();

			if (mode == 'off') {
				ok(dark(), `off, killed at write ${i}`);
				F.uciconf.orbo.leds.mode = 'on';
				job.tick();
			}

			eq(look(), F.normal, `${mode}, killed at write ${i}`);
		}
});

test('changed while dark: off again, and that is what comes back', () => {
	boot(BOARD, { mode: 'off' }, EVENING);
	job.tick();
	led_trigger('red:alarm', 'heartbeat');
	F.files[file('green:status', 'brightness')] = '9\n';
	job.tick();
	ok(dark());
	F.uciconf.orbo.leds.mode = 'on';
	job.tick();
	eq([trig('red:alarm'), val('green:status', 'brightness'), trig('green:lan-1')], ['heartbeat', '9', 'netdev']);
});

test('a LED driven by the hardware: reported, and its own state is not forgotten', () => {
	boot({ ...BOARD, 'amber:poe': { stuck: true, trigger: 'netdev', brightness: 1, attrs: { device_name: 'lan8', link: '1' } } }, { mode: 'off' }, EVENING);
	job.tick();
	job.tick();
	eq([call('status').dark, call('status').lit], [true, ['amber:poe']]);
	F.uciconf.orbo.leds.mode = 'on';
	job.tick();
	eq(look(), F.normal);
});

test('LEDs that come and go', () => {
	boot(BOARD, { mode: 'off' }, EVENING);
	F.listings[ROOT] = filter(keys(BOARD), (n) => n != 'green:wlan');
	job.tick();
	eq(trig('green:wlan'), 'phy0tpt');
	F.listings[ROOT] = keys(BOARD);
	job.tick();
	ok(dark());
	F.uciconf.orbo.leds.mode = 'on';
	job.tick();
	eq(look(), F.normal);
});

test('a 52-port switch', () => {
	const leds = {};

	for (let i = 1; i <= 52; i++)
		for (let c in ['green', 'amber'])
			leds[`${c}:lan-${i}`] = { max: 1, trigger: 'netdev', brightness: 0, attrs: { device_name: `lan${i}`, link: '1' } };

	boot(leds, { mode: 'off' }, EVENING);
	job.tick();
	eq([dark(), call('status').count], [true, 104]);
	job.release();
	eq([look(), state()], [F.normal, null], 'package removal, whatever the setting');
});

/* ── the plugin ──────────────────────────────────────────────────────── */

test('no LED of the case: nothing to offer', () => {
	const leds = {};

	for (let n in ['input3::capslock', 'mmc0::', 'platform::micmute', 'tpacpi::kbd_backlight'])
		leds[n] = { trigger: 'none', brightness: 0 };

	boot(leds, { mode: 'on' }, EVENING);
	eq([call('status').count, call('blink'), call('set', { mode: 'off' }), F.system], [0, 4, 4, []]);
	eq(call('set', { mode: 'on' }).mode, 'on');
	delete F.listings[ROOT];
	eq(call('status').count, 0, 'no /sys/class/leds');
});

test('status, set, blink', () => {
	boot(BOARD, { mode: 'on' }, NIGHT);
	eq(call('status'), {
		count: 6, mode: 'on', start: '22:00', stop: '07:00', clock: true, due: false, dark: false, lit: [], blink: 0, system_off: false,
	});
	eq(call('set', { mode: 'schedule', start: '23:30', stop: '23:30' }), 2);
	eq([call('set', { mode: 'schedule', start: '22:30', stop: '06:00' }).due, F.uciconf.orbo.leds, F.commits],
		[true, { '.type': 'leds', mode: 'schedule', start: '22:30', stop: '06:00' }, ['orbo']]);
	eq(F.system, ['/usr/libexec/orbo-leds tick </dev/null >/dev/null 2>&1 &']);
	call('set', { mode: 'off', start: '', stop: '' });
	eq(F.uciconf.orbo.leds.start, '22:30', 'the hours stay for the next time');
	eq([call('blink').blink, call('blink', { stop: true }).blink], [60, 0]);
	F.uciconf.system.sys.leds_off = '1';
	eq(call('status').system_off, true);
	F.uciconf.orbo = {};
	eq([call('set', { mode: 'off' }).mode, F.uciconf.orbo.leds['.type']], ['off', 'leds']);
});

done();
