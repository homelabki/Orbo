// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of `orbo.wifischedule` (#360, router/ucode/orbo-wifischedule.uc, router/libexec/orbo-wifischedule):
// hours and days when a Wi-Fi network is off. Days, windows, time zone and DST are the parental schedules'.
//
// Model: `config wifi_schedule '<id>'` in /etc/config/orbo: `list iface` (access point sections of the
// network), `list day` (sun…sat, the day the off time starts), `start` / `stop` (HH:MM, local time; a stop not
// after the start is the next day), `enabled`. A network is the access points with the same `network` and
// `ssid`, as on the Wi-Fi screen: a schedule covers all of them as soon as it names one, so renaming a
// network or adding a band keeps it.
//
// Off is `disabled 1` on the access points, never on a radio, so a mesh link on the same radio stays. What the
// schedule turned off is remembered in FILE ("holds"): only that is turned on again. A network the user turned
// off is never touched, and one the user turns on again while it is off by schedule stays on until that off
// time ends (a "skip", also what the "On until tomorrow" button sets).
//
// Temporary guest access (#359): a network with a running pass stays on, the schedule applies again when it
// ends; a guest Wi-Fi an expired pass turned off is never turned on.
//
// No I/O. Installed as /usr/share/ucode/orbo/wifischedule.uc, imported as 'orbo.wifischedule'.

'use strict';

import * as U from 'orbo.uciops';
import * as P from 'orbo.parental';
import { is_client } from 'orbo.mesh';
import { CLOCK, pass_of, pass_aps, stays_off } from 'orbo.guestpass';

/** Holds and skips. On flash: a router that restarts at night must still know what to turn on again. */
const FILE = '/etc/orbo/wifischedule.json';
/** The last failure, in RAM. */
const RUN = '/var/run/orbo/wifischedule.json';
/** What the plugin asks the job, in RAM: { <access point>: 'on' | 'auto' }. */
const REQUEST = '/var/run/orbo/wifischedule.req';
/** Present once NTP has set the clock since the start. */
const CLOCK_FILES = CLOCK;

const TYPE = 'wifi_schedule';
const LABEL = 'Wi-Fi schedule';
const MAX_SCHEDULES = 64;
const DAY = 1440;	// minutes

/** Seconds after the start during which a network off by schedule waits for the clock before it is turned on. */
const GRACE = 180;
/** Seconds before a change that did not hold is tried again. */
const RETRY = 600;

/** The schedules of the `orbo` config, in order; invalid ones are dropped. */
function schedules(cfg) {
	const out = [];

	for (let s in U.sections(cfg, 'orbo', TYPE)) {
		const start = P.minutes(s.start), stop = P.minutes(s.stop);
		const days = filter(P.DAYS, (d) => d in U.list(s, 'day')), ifaces = U.list(s, 'iface');

		if (start == null || stop == null || !length(days) || !length(ifaces) || length(out) >= MAX_SCHEDULES)
			continue;

		push(out, { id: s['.name'], enabled: s.enabled != '0', ifaces, days, start: s.start, stop: s.stop });
	}

	return out;
}

/**
 * The Wi-Fi networks: [{ ssid, network, ifaces: [sections], on: [sections not disabled], backhaul, schedules }].
 * `backhaul`: an access point of it carries other routers (WDS): never turned off.
 */
function networks(cfg) {
	const out = [], by = {}, all = schedules(cfg);

	for (let s in U.sections(cfg, 'wireless', 'wifi-iface')) {
		if ((U.opt(s, 'mode') ?? 'ap') != 'ap')
			continue;

		const network = U.list(s, 'network')[0] ?? '', ssid = U.opt(s, 'ssid') ?? '', k = `${network}|${ssid}`;

		if (!by[k]) {
			by[k] = { ssid, network, ifaces: [], on: [], backhaul: false };
			push(out, by[k]);
		}

		push(by[k].ifaces, s['.name']);

		if (U.opt(s, 'disabled') != '1')
			push(by[k].on, s['.name']);

		if (U.opt(s, 'wds') == '1')
			by[k].backhaul = true;
	}

	for (let n in out)
		n.schedules = filter(all, (s) => length(filter(s.ifaces, (i) => i in n.ifaces)) > 0);

	return out;
}

/**
 * Where a network's schedules are at Unix time `now`: { active, end?, next?, skip? } in Unix seconds. `end`:
 * end of the off time (absent: never ends); `next`: start of the next one; `skip`: until when "On until
 * tomorrow" would keep the network on: the end of the current off time, or of the one that starts within a
 * day, at most a day of it. Absent: nothing to skip.
 */
function when(list, now, tz) {
	const l = P.local(tz, now), x = l.wday * DAY + l.hour * 60 + l.min;

	// Minutes from now on the wall clock, also across a DST change.
	const at = (m) => {
		const t = now - l.sec + m * 60;

		return t + l.off - P.gmtoff(tz, t + l.off - P.gmtoff(tz, t));
	};

	const st = P.schedule_state(filter(list, (s) => s.enabled), x);
	const out = { active: st.active != null };

	if (st.end != null)
		out.end = at(st.end);

	if (st.next != null)
		out.next = at(st.next);

	if (out.active)
		out.skip = at(min(st.end ?? DAY, DAY));
	else if (st.next != null && st.next <= DAY)
		out.skip = at(st.next + min(P.schedule_state(filter(list, (s) => s.enabled), (x + st.next) % P.WEEK).end ?? DAY, DAY));

	return out;
}

/** The access points of the running guest access (#359). */
function passing(cfg) {
	const p = pass_of(cfg);

	return p ? map(pass_aps(cfg, p), (s) => s['.name']) : [];
}

const any_in = (n, ifaces) => length(filter(n.ifaces, (i) => i in ifaces)) > 0;

/** The end of the skip of network `n`, or null. */
function skip_of(n, state, now) {
	let t = null;

	for (let i in n.ifaces)
		if (state?.skip?.[i] > now)
			t = max(t ?? 0, state.skip[i]);

	return t;
}

/**
 * What to do now. `cfg`: the committed orbo and wireless; `state`: FILE; `env`: { now, tz, clock (set since
 * the start), uptime, requests? }.
 * Returns { set: { <access point>: '1' | '' }, state, networks: [ssid…] }: `state` is what FILE must hold
 * before the change: the new holds are in it already, those to turn on are still there (settle()).
 */
function plan(cfg, state, env) {
	const off = { ...(state?.off ?? {}) }, skip = {}, set = {}, names = [];
	const nets = networks(cfg), known = {}, now = env.now, follower = is_client(cfg);
	const pass = passing(cfg), expired = stays_off(cfg);

	for (let i, t in state?.skip ?? {})
		if (t > now)
			skip[i] = t;

	for (let n in nets) {
		const w = when(n.schedules, now, env.tz), before = length(set), guests = any_in(n, pass);
		const keep_on = (until) => { for (let i in n.ifaces) skip[i] = until; };

		for (let i in n.ifaces)
			known[i] = true;

		for (let i in n.ifaces) {
			if (env.requests?.[i] == 'on' && w.skip)
				keep_on(w.skip);
			else if (env.requests?.[i] == 'auto')
				for (let j in n.ifaces)
					delete skip[j];
		}

		// Off since a guest access expired: only a person turns it on again.
		if (expired && n.network == 'guest')
			for (let i in n.ifaces)
				delete off[i];

		// Turned on again by the user (or for a guest access, then the schedule comes back after it) while off by schedule.
		for (let i in n.ifaces) {
			if (!off[i] || !(i in n.on))
				continue;

			delete off[i];

			if (env.clock && w.active && !guests && env.requests?.[i] != 'auto')
				keep_on(w.skip);
		}

		const held = filter(n.ifaces, (i) => off[i]);

		// An access point that follows a main router gets its hours from there.
		if (env.clock && w.active && !follower && !n.backhaul && !guests && skip_of(n, { skip }, now) == null) {
			for (let i in n.on) {
				set[i] = '1';
				off[i] = 1;
			}
		}
		else if (env.clock || guests || env.uptime >= GRACE)
			for (let i in held)
				set[i] = '';

		if (length(set) > before)
			push(names, n.ssid);
	}

	for (let i in keys(off))
		if (!known[i])
			delete off[i];

	for (let i in keys(skip))
		if (!known[i])
			delete skip[i];

	return { set, state: { off, skip }, networks: names };
}

/** FILE after the change `set` was kept or undone: a hold is an access point of `state` that is off in `cfg`. */
function settle(cfg, state, set) {
	const off = {};

	for (let i in keys(state.off))
		if (U.opt(cfg.wireless?.[i], 'disabled') == '1')
			off[i] = 1;

	return { off, skip: state.skip };
}

/** The staged change. */
function ops_of(set) {
	return map(keys(set), (i) => ({ op: 'set', config: 'wireless', section: i, values: { disabled: set[i] } }));
}

function label_of(p) {
	const on = length(filter(values(p.set), (v) => v == '')) > 0, off = length(filter(values(p.set), (v) => v == '1')) > 0;

	return substr(`${LABEL}: ${join(', ', p.networks)}${on && off ? '' : on ? ' on' : ' off'}`, 0, 120);
}

/** The `status` reply. */
function view(cfg, state, run, env) {
	const out = { now: env.now, clock: env.clock, follower: is_client(cfg), networks: [] };

	if (run?.failed != null)
		out.failed = true;

	for (let n in networks(cfg)) {
		if (!length(n.schedules))
			continue;

		const w = when(n.schedules, env.now, env.tz), skip = skip_of(n, state, env.now);
		const v = {
			ssid: n.ssid, network: n.network, ifaces: n.ifaces, backhaul: n.backhaul, pass: any_in(n, passing(cfg)),
			off: length(filter(n.ifaces, (i) => state?.off?.[i] && !(i in n.on))) > 0,
			active: w.active,
			busy: length(filter(n.ifaces, (i) => env.requests?.[i])) > 0,
		};

		for (let k in ['end', 'next'])
			if (w[k] != null)
				v[k] = w[k];

		if (skip != null)
			v.skipped = skip;
		else if (w.skip != null)
			v.skip = w.skip;

		push(out.networks, v);
	}

	return out;
}

/** Holds that may be turned on without looking at the time (package removal). */
function releasable(cfg, state) {
	const expired = stays_off(cfg);

	return filter(keys(state?.off ?? {}), (i) => {
		const s = cfg.wireless?.[i];

		return U.opt(s, 'disabled') == '1' && !(expired && U.list(s, 'network')[0] == 'guest');
	});
}

/** The network with access point `iface`, or null. */
function network_of(cfg, iface) {
	return filter(networks(cfg), (n) => iface in n.ifaces)[0];
}

export {
	FILE, RUN, REQUEST, CLOCK_FILES, TYPE, LABEL, GRACE, RETRY,
	schedules, networks, network_of, when, plan, settle, releasable, ops_of, label_of, view
};
