// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.leds` (#400, docs/api.md): the device's own lights.
//
//   status   how many LEDs Orbo can drive (0: the UI shows nothing), the settings, what goes on now
//   set      on, off, or off at night (orbo.leds in /etc/config/orbo)
//   blink    all of them for a minute, to find the device; or stop
//
// router/libexec/orbo-leds writes the LEDs, in the background: with dozens of them, and /etc/init.d/led
// after them, it can take seconds on a small CPU. Not a network change: saved directly, no safe apply.

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as L from 'orbo.leds';
import { parse_tz } from 'orbo.parental';
import { files } from 'orbo.files';
import * as R from 'orbo.rpc';

const F = files(fs);
const S = L.sysfs(fs);
const plain = R.guard('orbo.leds');

const background = (cmd) => system(`${L.RUNNER} ${cmd} </dev/null >/dev/null 2>&1 &`);

function status() {
	const c = cursor(), s = L.settings(c.get_all('orbo', L.SECTION)), st = F.load(L.STATE), names = S.names();
	const env = { now: time(), clock: length(filter(L.CLOCK, (f) => fs.stat(f))) > 0 };
	let sys = null;

	c.foreach('system', 'system', (x) => { sys ??= x; });
	env.tz = parse_tz(sys?.timezone);

	return {
		count: length(names), ...s,
		clock: env.clock,
		// What they should be when nothing blinks; `dark` is what was done.
		due: L.wants_dark(s, env),
		dark: st?.now == 'dark' && !st.pending,
		lit: st?.now == 'dark' ? slice(filter(names, (led) => S.live(led)), 0, 64) : [],
		blink: L.blinking(st, clock(true)[0]),
		// OpenWrt's own switch: /etc/init.d/led then turns everything off, also after Orbo.
		system_off: sys?.leds_off == '1',
	};
}

const none = (req) => R.fail(req, 'not-found', 'this device has no LED Orbo can drive', { leds: 'not-found' });

function m_set(req, args) {
	const bad = L.issues(args);

	if (length(bad))
		return R.fail(req, 'invalid', 'bad LED settings', bad);

	// Turning them back on is always allowed.
	if (args.mode != 'on' && !length(S.names()))
		return none(req);

	const c = cursor();

	if (c.get('orbo', L.SECTION) != 'leds')
		c.set('orbo', L.SECTION, 'leds');

	c.set('orbo', L.SECTION, 'mode', args.mode);

	if (args.mode == 'schedule')
		for (let k in ['start', 'stop'])
			c.set('orbo', L.SECTION, k, args[k]);

	if (!c.commit('orbo'))
		return R.fail(req, 'unknown', 'cannot save /etc/config/orbo');

	background('tick');

	return status();
}

function m_blink(req, args) {
	if (args.stop) {
		background('stop');

		return { ...status(), blink: 0 };
	}

	if (!length(S.names()))
		return none(req);

	background('blink');

	return { ...status(), blink: L.BLINK };
}

return {
	'orbo.leds': {
		status: { args: {}, call: plain(status) },
		set: { args: { mode: '', start: '', stop: '' }, call: plain(m_set) },
		blink: { args: { stop: false }, call: plain(m_blink) },
	},
};
