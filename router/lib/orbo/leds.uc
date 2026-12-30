// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The device's own lights (#400): off always or at night, and blinking for a minute to find it. Used by
// router/ucode/orbo-leds.uc (status, settings) and router/libexec/orbo-leds (the only one that writes LEDs).
//
// What the kernel gives in /sys/class/leds is all Orbo can drive. Lights wired straight to a switch chip or a
// PHY are not in there (most port lights of a managed switch), and some that are there ignore what is written:
// read() tells which ones still report being lit, nothing more can be known from software.
//
// Nothing of /etc/config/system is written, so the user's own `led` sections stay as they are. Before the
// first change the state of every LED (trigger, its options, brightness, colour) is kept in STATE, in RAM:
//   - back to normal writes that state again, then runs /etc/init.d/led start for the UCI sections, which may
//     have changed meanwhile;
//   - after a restart the kernel and OpenWrt have set the LEDs up from scratch and STATE is gone: normal again,
//     whatever was going on before. init.d/orbo-leds then turns them off once more when they should be.
//
// The fs module is passed in (as for orbo.sensors), so the unit tests use a fake sysfs.
// Installed as /usr/share/ucode/orbo/leds.uc, imported as 'orbo.leds'.

'use strict';

import * as P from 'orbo.parental';
import { CLOCK as NTP_CLOCK } from 'orbo.guestpass';

const SYSFS = '/sys/class/leds';
/** In RAM, and only there while something is to be done: the cron line tests it before starting ucode. */
const STATE = '/var/run/orbo/leds.json';
const LOCK = '/var/run/orbo/leds.lock';
const RUNNER = '/usr/libexec/orbo-leds';
/** Present once NTP has set the clock since the start (as for the Wi-Fi schedules). */
const CLOCK = NTP_CLOCK;

/** The section of /etc/config/orbo. */
const SECTION = 'leds';
const MODES = ['on', 'off', 'schedule'];
const START = '22:00', STOP = '07:00';

/** Seconds a blink lasts. */
const BLINK = 60;
/** Milliseconds on, then off: one flash per second (more than three per second can trigger seizures). */
const HALF = 500;

/**
 * Not lights of the case: keyboards and laptops (x86), and the card reader LED every SD host registers, wired
 * to nothing on nearly all boards.
 */
const IGNORED = /^(input[0-9]+::.*|mmc[0-9]+::|.*::(kbd_backlight|numlock|capslock|scrolllock|compose|kana|mute|micmute))$/;

/** Options a trigger adds next to `trigger`; only those that exist are kept. netdev wants its device first. */
const ATTRS = [
	'device_name', 'delay_on', 'delay_off', 'invert', 'inverted', 'gpio', 'desired_brightness', 'pattern', 'repeat',
	'port_mask', 'speed_mask', 'port_state', 'mode', 'link', 'link_10', 'link_100', 'link_1000', 'link_2500',
	'link_5000', 'link_10000', 'half_duplex', 'full_duplex', 'tx', 'rx', 'tx_err', 'rx_err', 'interval',
];

/* ── settings and time (pure) ────────────────────────────────────────── */

const is_time = (v) => P.minutes(v) != null;

/** `orbo.leds` → { mode, start, stop }, with defaults for missing or invalid options. */
function settings(sec) {
	const start = is_time(sec?.start) ? sec.start : START, stop = is_time(sec?.stop) ? sec.stop : STOP;

	return { mode: sec?.mode in MODES && !(sec.mode == 'schedule' && start == stop) ? sec.mode : 'on', start, stop };
}

/** Problems with settings from the UI: { field: code }, empty when fine. Times count for a schedule only. */
function issues(s) {
	const out = {};

	if (!(s?.mode in MODES))
		out.mode = 'bad-value';

	if (s?.mode == 'schedule') {
		for (let k in ['start', 'stop'])
			if (!is_time(s[k]))
				out[k] = 'bad-value';

		if (!length(out) && s.start == s.stop)
			out.stop = 'bad-value';
	}

	return out;
}

/** Whether `now` (Unix seconds) is between start and stop on the wall clock; a stop before the start is the next day. */
function at_night(s, now, tz) {
	const l = P.local(tz, now), x = l.hour * 60 + l.min, a = P.minutes(s.start), b = P.minutes(s.stop);

	return a < b ? x >= a && x < b : x >= a || x < b;
}

/** Should the LEDs be dark? `env`: { now, tz, clock }. Without a clock that was set, a schedule does nothing. */
function wants_dark(s, env) {
	return s.mode == 'off' || (s.mode == 'schedule' && env.clock && at_night(s, env.now, env.tz));
}

/** 'blink' | 'dark' | 'normal'. `state`: STATE; `env.mono`: seconds since the start (a blink ignores clock jumps). */
function target(s, state, env) {
	return state?.until > env.mono ? 'blink' : wants_dark(s, env) ? 'dark' : 'normal';
}

/** Seconds of blinking left. */
function blinking(state, mono) {
	return state?.until > mono ? min(state.until - mono, BLINK) : 0;
}

/* ── sysfs ───────────────────────────────────────────────────────────── */

function sysfs(fs, root) {
	root ??= SYSFS;

	const get = (led, attr) => {
		const v = fs.readfile(`${root}/${led}/${attr}`);

		return v == null ? null : trim(v);
	};
	// A driver may refuse a value: nothing to do about it, and the other LEDs still count.
	const put = (led, attr, v) => fs.writefile(`${root}/${led}/${attr}`, `${v}\n`);
	const num = (led, attr) => int(get(led, attr) ?? 0) || 0;
	const trigger = (led) => match(get(led, 'trigger') ?? '', /\[([^\]]+)\]/)?.[1] ?? 'none';

	/** The LEDs Orbo can drive, by name. */
	function names() {
		return sort(filter(fs.lsdir(root) ?? [], (n) => !match(n, IGNORED) && num(n, 'max_brightness') > 0));
	}

	/** Lit, or something may light it again. `stuck`: known to stay lit whatever is written, only a trigger counts. */
	const live = (led, stuck) => trigger(led) != 'none' || (!stuck && num(led, 'brightness') > 0);

	/** Those of `names` that still say they are lit: they ignore what was written, or something else drives them. */
	const lit = () => filter(names(), (led) => live(led));

	function capture(led) {
		const s = { trigger: trigger(led), brightness: num(led, 'brightness'), attrs: {} };
		const color = get(led, 'multi_intensity');

		if (color != null)
			s.color = color;

		if (s.trigger == 'none')
			return s;

		for (let a in ATTRS) {
			const v = get(led, a);

			if (v != null)
				s.attrs[a] = v;
		}

		// usbport: one file per USB port.
		for (let p in fs.lsdir(`${root}/${led}/ports`) ?? [])
			s.attrs[`ports/${p}`] = get(led, `ports/${p}`) ?? '0';

		return s;
	}

	function off(led) {
		if (trigger(led) != 'none')
			put(led, 'trigger', 'none');

		put(led, 'brightness', 0);
	}

	function blink(led) {
		// A colour LED never given a colour would blink black.
		const color = get(led, 'multi_intensity');

		if (color != null && !match(color, /[1-9]/))
			put(led, 'multi_intensity', replace(color, /[0-9]+/g, get(led, 'max_brightness')));

		put(led, 'trigger', 'none');
		put(led, 'brightness', get(led, 'max_brightness'));
		put(led, 'trigger', 'timer');
		put(led, 'delay_on', HALF);
		put(led, 'delay_off', HALF);
	}

	function restore(led, s) {
		put(led, 'trigger', 'none');

		if (s.color != null)
			put(led, 'multi_intensity', s.color);

		put(led, 'brightness', s.brightness);

		if (s.trigger == 'none')
			return;

		put(led, 'trigger', s.trigger);

		// Zeros before ones: netdev refuses `link` together with a single speed.
		for (let zero in [true, false])
			for (let a, v in s.attrs)
				if (a == 'device_name' ? zero : (v == '0') == zero)
					put(led, a, v);

		// Never 0 here: the kernel takes that as "remove the trigger".
		if (s.trigger == 'default-on' && s.brightness > 0)
			put(led, 'brightness', s.brightness);
	}

	return { names, live, lit, capture, off, blink, restore };
}

export {
	SYSFS, STATE, LOCK, RUNNER, SECTION, MODES, START, STOP, BLINK, HALF, CLOCK,
	settings, issues, at_night, wants_dark, target, blinking, sysfs
};
