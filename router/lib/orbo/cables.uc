// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Cable health (#393): a port that links slower than it usually does, a port whose receive errors keep
// growing, and a network loop. Pure logic, no I/O (router/tests/unit/cables.test.uc); the once-a-minute
// sampler is router/libexec/orbo-cables, the UI reads it through `orbo.ports health`.
// Installed as /usr/share/ucode/orbo/cables.uc, imported as 'orbo.cables'.
//
// State (RAM, /tmp/orbo/cables/state.json; `up` values are seconds of the monotonic clock):
//   { up, log, ports: { dev: port }, own: { dev: [[up, count]…] }, loop: { ports: { dev: up }, told },
//     learned: { dev: { speed, macs: { mac: hits } } }, dirty, saved }
//   port: { speed, relinks, age, act, macs, pk, er, w: [up, errors, packets], bad: [[up, errors]…],
//           slow, noisy, paused, stp, told: { slow, errors, paused } }
// Only `learned` goes to flash (/etc/orbo/cables.json), once a day at most.

'use strict';

const DIR = '/tmp/orbo/cables';
const DB = '/etc/orbo/cables.json';

/** Seconds a port holds a speed before it counts as its usual speed. */
const LEARN = 600;

/**
 * A slower link counts only while the device behind it is awake: a sleeping computer drops to 10 or 100 Mbps
 * on purpose and sends next to nothing. So many packets a minute received = awake; SLOW seconds of it (less
 * the quiet ones) raise the alert.
 */
const AWAKE = 30;
const SLOW = 600;

/** Another device on the port, slower for this long: its speed becomes the usual one. */
const RELEARN = 3600;

/**
 * Receive errors: a window of WINDOW seconds is bad from ERR_MIN errors and one packet in ERR_RATIO; BAD_MIN
 * bad windows within BAD_SPAN seconds raise the alert, ERR_CLEAR seconds without one end it.
 */
const WINDOW = 300;
const ERR_MIN = 10;
const ERR_RATIO = 10000;
const BAD_MIN = 3;
const BAD_SPAN = 3600;
const ERR_CLEAR = 10800;

/** Loop: OWN_MIN of the router's own packets back within OWN_SPAN seconds; over after LOOP_CLEAR quiet seconds. */
const OWN_MIN = 10;
const OWN_SPAN = 120;
const LOOP_CLEAR = 600;

/** Seconds STP holds a linked port blocked before it is reported (it also passes through that state at link up). */
const STP_MIN = 60;

/** The same problem on the same port is told once a day at most. */
const TELL_EVERY = 86400;

/** Flash: once a day at most. */
const SAVE_EVERY = 86400;

/** Longest time one run accounts for (cron late, clock stopped). */
const MAX_STEP = 180;

/** MAC addresses remembered per port: pruned to KEEP (the most seen) when there are more than CAP. */
const CAP = 16, KEEP = 8, SESSION_CAP = 32;

const RE_MAC = /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/;

/** net/bridge/br_fdb.c, br_fdb_update(): a packet came in with an address of the bridge itself. */
const RE_OWN = /: received packet on ([A-Za-z0-9_.-]+) with own address as source address/;

function object(v) {
	return type(v) == 'object' ? v : {};
}

function num(v) {
	return type(v) == 'int' && v >= 0 ? v : null;
}

/** The learned speeds of a file or of the state, without anything malformed. */
function check_learned(v) {
	const out = {};

	for (let d, l in object(v))
		if (type(l) == 'object' && num(l.speed)) {
			out[d] = { speed: l.speed, macs: {} };

			for (let m, n in object(l.macs))
				if (match(m, RE_MAC) && num(n))
					out[d].macs[m] = n;
		}

	return out;
}

/** The state to go on with: `ram` (state.json), else a new one from `db` (cables.json); either may be null. */
function check_state(ram, db) {
	if (type(ram) == 'object' && type(ram.ports) == 'object' && num(ram.up) != null) {
		ram.learned = check_learned(ram.learned);
		ram.own = object(ram.own);
		return ram;
	}

	return { ports: {}, own: {}, learned: check_learned(db?.learned), saved: num(db?.saved) ?? 0 };
}

/** What goes to flash. */
function snapshot(st, now) {
	return { saved: now, learned: st.learned };
}

function save_due(st, now) {
	// A clock that moved back (no battery, no time server yet) must not block saving for ever.
	return !!st.dirty && (now - st.saved >= SAVE_EVERY || st.saved - now >= SAVE_EVERY);
}

function saved(st, now) {
	delete st.dirty;
	st.saved = now;
}

/** The most seen MACs once there are more than CAP. */
function prune(macs) {
	if (length(macs) <= CAP)
		return macs;

	const out = {};

	for (let m in slice(sort(keys(macs), (a, b) => macs[b] - macs[a]), 0, KEEP))
		out[m] = macs[m];

	return out;
}

function shared(a, b) {
	for (let m in a)
		if (b[m] != null)
			return true;

	return false;
}

/**
 * Is the device behind the port the one its usual speed was learned with? Told by the MAC addresses in the
 * bridge's table: 'same', 'other' or 'unknown'. A port outside a bridge (WAN) has no such table: what is
 * plugged there hardly ever changes, so 'same'.
 */
function who(bridged, learned, macs) {
	if (!bridged)
		return 'same';

	if (!length(macs))
		return 'unknown';

	return shared(macs, learned.macs) ? 'same' : 'other';
}

/** The same problem on the same port was not told today. */
function tell(told, kind, up) {
	if (told[kind] != null && up - told[kind] < TELL_EVERY)
		return false;

	told[kind] = up;
	return true;
}

function step_speed(st, d, p, o, dt, pk, up, events) {
	if (!o.speed)
		return;

	const changed = o.speed != p.speed;

	if (changed) {
		p.speed = o.speed;
		p.age = 0;
		p.act = 0;
		p.macs = {};
	}
	else {
		p.age += dt;

		// Unplugged and plugged again between two runs: maybe another device.
		if (o.relinks != p.relinks)
			p.macs = {};
	}

	p.relinks = o.relinks;

	for (let m in o.macs ?? [])
		if (p.macs[m] != null || length(p.macs) < SESSION_CAP)
			p.macs[m] = (p.macs[m] ?? 0) + 1;

	const l = st.learned[d];

	if (!l || o.speed >= l.speed) {
		if (p.slow) {
			delete p.slow;
			push(events, { kind: 'restored', device: d, speed: o.speed });
		}

		if (p.age < LEARN)
			return;

		if (!l || o.speed > l.speed || (length(p.macs) && !shared(p.macs, l.macs))) {
			// A new usual speed, or another device at the same one.
			st.learned[d] = { speed: o.speed, macs: prune({ ...p.macs }) };
			st.dirty = true;
			return;
		}

		for (let m in o.macs ?? [])
			l.macs[m] = min((l.macs[m] ?? 0) + 1, 100000);

		l.macs = prune(l.macs);
		return;
	}

	// The minute in which the speed changed is not counted: part of it was at the other speed.
	if (dt && pk != null && !changed)
		p.act = pk * 60 >= AWAKE * dt ? min(p.act + dt, SLOW * 2) : max(p.act - dt, 0);

	const w = who(o.bridged, l, p.macs);

	if (w == 'other') {
		delete p.slow;

		if (p.age >= RELEARN && p.act >= SLOW) {
			st.learned[d] = { speed: o.speed, macs: prune({ ...p.macs }) };
			st.dirty = true;
		}
	}
	else if (w == 'same' && p.act >= SLOW && !p.slow) {
		p.slow = true;

		if (tell(p.told, 'slow', up))
			push(events, { kind: 'slow', device: d, speed: o.speed, usual: l.speed });
	}
}

/** Errors received in the bad windows of the last hour. */
function recent_errors(p, up) {
	let n = 0;

	for (let b in p.bad ?? [])
		if (up - b[0] <= BAD_SPAN)
			n += b[1];

	return n;
}

function step_errors(d, p, er, pk, up, events) {
	if (er == null)
		return;

	p.w ??= [up, 0, 0];
	p.bad ??= [];
	p.w[1] += er;
	p.w[2] += pk ?? 0;

	if (up - p.w[0] >= WINDOW) {
		if (p.w[1] >= ERR_MIN && p.w[1] * ERR_RATIO >= p.w[2])
			push(p.bad, [up, p.w[1]]);

		p.w = [up, 0, 0];
	}

	while (length(p.bad) && up - p.bad[0][0] > ERR_CLEAR)
		shift(p.bad);

	if (p.noisy) {
		if (!length(p.bad))
			delete p.noisy;
	}
	else if (length(filter(p.bad, (b) => up - b[0] <= BAD_SPAN)) >= BAD_MIN) {
		p.noisy = true;

		if (tell(p.told, 'errors', up))
			push(events, { kind: 'errors', device: d, count: recent_errors(p, up) });
	}
}

/** Growth of a counter; 0 when it went back (driver reloaded, 32-bit wrap), null when unknown. */
function growth(now, before) {
	return now == null || before == null ? null : max(now - before, 0);
}

function step_port(st, d, o, dt, up, events) {
	const p = st.ports[d] ??= { age: 0, act: 0, macs: {}, told: {} };

	if (!o.carrier) {
		// No link: the errors were this cable's; a slow link is forgotten once it stays unplugged.
		for (let k in ['bad', 'w', 'noisy', 'stp', 'paused', 'pk', 'er'])
			delete p[k];

		p.down = (p.down ?? 0) + dt;

		if (p.down >= 90)
			st.ports[d] = { age: 0, act: 0, macs: {}, told: p.told, down: p.down };

		return;
	}

	delete p.down;

	const pk = growth(o.packets, p.pk), er = growth(o.errors, p.er);

	p.pk = o.packets;
	p.er = o.errors;
	step_speed(st, d, p, o, dt, pk, up, events);
	step_errors(d, p, er, pk, up, events);

	if (!o.blocked) {
		delete p.stp;
		delete p.paused;
		return;
	}

	p.stp = p.stp == null ? 0 : p.stp + dt;

	if (p.stp >= STP_MIN && !p.paused) {
		p.paused = true;

		if (tell(p.told, 'paused', up))
			push(events, { kind: 'paused', device: d });
	}
}

function step_loop(st, own, ports, up, events) {
	const n = {};
	let storm = false;

	for (let d, c in own ?? {})
		if (ports[d])
			push(st.own[d] ??= [], [up, c]);

	for (let d in keys(st.own)) {
		st.own[d] = filter(st.own[d], (x) => up - x[0] < OWN_SPAN);
		n[d] = 0;

		for (let x in st.own[d])
			n[d] += x[1];

		if (!n[d])
			delete st.own[d];

		storm ||= n[d] >= OWN_MIN;
	}

	const before = length(st.loop?.ports);

	if (storm || before) {
		st.loop ??= { ports: {} };
		st.loop.ports ??= {};

		for (let d in keys(st.own))
			st.loop.ports[d] = max(st.loop.ports[d] ?? 0, st.own[d][-1][0]);

		for (let d in keys(st.loop.ports))
			if (up - st.loop.ports[d] > LOOP_CLEAR)
				delete st.loop.ports[d];
	}

	if (storm && !before && tell(st.loop, 'told', up))
		push(events, { kind: 'loop', devices: sort(keys(st.loop.ports)) });
}

/**
 * One run. `o`: { up (monotonic s), ports: { dev: { carrier, speed, relinks, packets, errors, macs, bridged,
 * blocked } }, own: { dev: packets of the router's own that came back } }. Changes `st`; returns what to tell:
 * [{ kind: 'slow' | 'errors' | 'loop' | 'paused' | 'restored', device | devices, … }].
 */
function step(st, o) {
	const events = [];
	const dt = st.up == null ? 0 : min(max(o.up - st.up, 0), MAX_STEP);

	st.up = o.up;

	for (let d in keys(st.ports))
		if (!o.ports[d])
			delete st.ports[d];

	for (let d, x in o.ports)
		step_port(st, d, x, dt, o.up, events);

	step_loop(st, o.own, o.ports, o.up, events);

	return events;
}

/**
 * The router's own packets that came back, per port, from logd's `log read` reply: kernel lines after `last`
 * (an id). → { last, own: { dev: count } }. The first call (`last` null) only finds the last id. logd that
 * restarted counts from 0 again.
 */
function own_packets(reply, last) {
	const own = {}, lines = type(reply?.log) == 'array' ? reply.log : [];
	let top = null;

	for (let l in lines)
		if (type(l?.id) == 'int' && (top == null || l.id > top))
			top = l.id;

	if (top == null)
		return { last, own };

	if (last != null)
		for (let l in lines) {
			// Source 0 is the kernel: nothing on the network can write such a line.
			if (l?.source !== 0 || type(l.msg) != 'string' || (last <= top && l.id <= last) || index(l.msg, 'own address') < 0)
				continue;

			const m = match(l.msg, RE_OWN);

			if (m)
				own[m[1]] = (own[m[1]] ?? 0) + 1;
		}

	return { last: top, own };
}

/**
 * Errors that point at the cable: bad checksums and frames, or what is left of the total without the
 * packets that were too long or found no room (`s`: rx_* counters; null when the driver gives none).
 */
function cable_errors(s) {
	if (s.errors == null && s.crc == null)
		return null;

	return max((s.crc ?? 0) + (s.frame ?? 0),
		(s.errors ?? 0) - (s.length ?? 0) - (s.over ?? 0) - (s.fifo ?? 0) - (s.missed ?? 0));
}

/** "This speed is normal": the speed the port has now is its usual one; without a link it is learned again. */
function reset_speed(st, d) {
	const p = st.ports[d];

	delete st.learned[d];

	if (p?.speed && !p.down)
		st.learned[d] = { speed: p.speed, macs: prune({ ...p.macs }) };

	delete p?.slow;
	delete p?.told?.slow;
	st.dirty = true;
}

/** "I replaced the cable": counts the errors from zero, and tells again if they come back. */
function reset_errors(st, d) {
	const p = st.ports[d];

	for (let k in ['noisy', 'bad', 'w'])
		delete p?.[k];

	delete p?.told?.errors;
}

/** `orbo.ports health` for the ports `devices`; `st` null before the first run. */
function view(st, devices) {
	const out = { checked: num(st?.up) != null, ports: [], loop: null };

	for (let d in devices) {
		const p = st?.ports?.[d], l = st?.learned?.[d], r = { device: d, usual: l?.speed ?? null };

		if (p?.slow && l)
			r.slow = { speed: p.speed, usual: l.speed };

		if (p?.noisy)
			r.errors = recent_errors(p, st.up);

		if (p?.paused)
			r.paused = true;

		push(out.ports, r);
	}

	const lp = filter(devices, (d) => st?.loop?.ports?.[d] != null);

	if (length(lp))
		out.loop = { devices: lp };

	return out;
}

export {
	DIR, DB, LEARN, SLOW, RELEARN, WINDOW, BAD_SPAN, ERR_CLEAR, OWN_MIN, LOOP_CLEAR, TELL_EVERY, SAVE_EVERY, CAP, KEEP,
	check_state, snapshot, save_due, saved, step, own_packets, cable_errors, reset_speed, reset_errors, view
};
