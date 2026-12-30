// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of updating access points from the main router (#394), inside the messages of orbo.wifisync
// (#354): nothing new is reachable without a sign-in, and nothing connects to an access point.
//
//   main router    keeps a queue: one access point at a time. Its reply to the one whose turn it is carries
//                  an order: a random id, nothing else (no package, no version, no address).
//   access point   when its own switch is on, runs its self-update (#225, orbo.packages: update, self,
//                  upgrade orbo) from its own signed feed, and says how it went with its version.
//
// The next access point gets its order only once this one is back with the main router's version or newer.
// Anything else stops the queue. No I/O here. Installed as /usr/share/ucode/orbo/apupdate.uc.

'use strict';

/** The queue: on the flash (a few small writes per update), so a restart of the main router keeps it. */
const FILE = '/etc/orbo/apupdate.json';

/** Seconds: to come and take its order (it asks every minute), then to be back with the new version. */
const PICKUP = 300;
const FINISH = 900;

/** Requests with a device list but no version before an access point is said to have an Orbo without #394. */
const OLD_AFTER = 3;

/** Why an access point did not update, as it says it. */
const REASONS = ['off', 'feed', 'lists', 'refused', 'install'];

const ACTIVE = ['waiting', 'sent', 'running'];

function is_id(v) {
	return type(v) == 'string' && length(v) == 16 && match(v, /^[0-9a-f]+$/) != null;
}

/** An apk version as shown and compared: `1.8.0-r1`. */
function is_version(v) {
	return type(v) == 'string' && match(v, /^[0-9][0-9A-Za-z._~+-]{0,39}$/) != null;
}

/** -1, 0 or 1. Orbo's versions are numbers: `1.10.0-r1` is after `1.9.3-r2`. */
function compare(a, b) {
	const parts = (v) => {
		const m = match(v, /^([0-9.]+)[^-]*(-r([0-9]+))?/);
		const n = map(split(m?.[1] ?? '0', '.'), (x) => int(x) || 0);

		while (length(n) < 4)
			push(n, 0);

		return [...slice(n, 0, 4), int(m?.[3] ?? 0)];
	};
	const x = parts(a), y = parts(b);

	for (let i = 0; i < length(x); i++)
		if (x[i] != y[i])
			return x[i] < y[i] ? -1 : 1;

	return 0;
}

/** The version of package orbo in apk's database, or null. Reads one record: the file is long, the CPU small. */
function installed(db) {
	const text = `\n${db ?? ''}`;
	const at = index(text, '\nP:orbo\n');

	if (at < 0)
		return null;

	const v = match(split(substr(text, at + 1, 400), '\n\n')[0], /\nV:([^\n]+)/)?.[1];

	return is_version(v) ? v : null;
}

/* ── main router ─────────────────────────────────────────────────────── */

/** What an access point says ({ v, on, o? }), rebuilt field by field, or null. */
function clean(u) {
	if (type(u) != 'object' || !is_version(u.v))
		return null;

	const out = { v: u.v, on: u.on === true };

	if (is_id(u.o?.id) && u.o.s in ['running', 'done', 'failed']) {
		out.o = { id: u.o.id, s: u.o.s };

		if (u.o.s == 'failed')
			out.o.e = u.o.e in REASONS ? u.o.e : 'install';
	}

	return out;
}

/** Notes what a believed request says in `seen` (RAM). `devices`: it had a device list, as each minute's first one. */
function note(seen, u, devices) {
	if (u) {
		seen.orbo = u.v;
		seen.updates = u.on;
		delete seen.old;
	}
	else if (devices) {
		seen.old = (seen.old ?? 0) + 1;

		if (seen.old >= OLD_AFTER) {
			delete seen.orbo;
			delete seen.updates;
		}
	}
}

/** `on`, `off` (its switch), `old` (an Orbo without this: update it by hand once), `unknown` (no news yet). */
function readiness(seen) {
	if (seen?.orbo != null)
		return seen.updates ? 'on' : 'off';

	return (seen?.old ?? 0) >= OLD_AFTER ? 'old' : 'unknown';
}

/** `list`: [{ id, name, order }], `order` a random id each. `expect`: this router's own version. */
function start(list, expect, now) {
	return { at: now, expect, items: map(list, (p) => ({ id: p.id, name: p.name, order: p.order, state: 'waiting' })) };
}

const current = (q) => q && !q.end ? filter(q.items, (i) => i.state in ACTIVE)[0] : null;

function finish(q, end) {
	for (let i in q.items)
		if (i.state in ACTIVE)
			i.state = 'skipped';

	q.end = end;
}

function fail(q, item, error) {
	item.state = 'failed';
	item.error = error;
	finish(q, 'stopped');
}

/** Brings the queue up to `now` (called whenever it is read or an access point asks). True when it changed. */
function settle(q, now) {
	if (!q || q.end)
		return false;

	const c = current(q);

	if (!c) {
		finish(q, 'done');
		return true;
	}

	if (q.cancel && c.state == 'waiting') {
		finish(q, 'cancelled');
		return true;
	}

	// Since its turn came, then since it took its order. A clock set back starts the wait again.
	if (c.since == null || c.since > now) {
		c.since = now;
		return true;
	}

	if (now - c.since > (c.state == 'waiting' ? PICKUP : FINISH)) {
		fail(q, c, c.state == 'waiting' ? 'no-answer' : 'timeout');
		return true;
	}

	return false;
}

/** What access point `id` said (clean) of its order. True when the queue changed. */
function heard(q, id, u, now) {
	const c = current(q);

	if (!c || c.id != id || !u)
		return false;

	if (c.version != u.v)
		c.version = u.v;

	if (u.o?.id != c.order)
		return false;

	// `lists`: a feed did not answer and there is nothing newer. Fine when it already has the version expected.
	const settled = u.o.s == 'done' || (u.o.s == 'failed' && u.o.e == 'lists' && compare(u.v, q.expect) >= 0);

	if (!settled && u.o.s == 'failed')
		fail(q, c, u.o.e);
	else if (settled) {
		if (compare(u.v, q.expect) < 0)
			fail(q, c, 'version');
		else
			c.state = 'done';
	}
	else if (c.state == 'running')
		return false;
	else
		c.state = 'running';

	settle(q, now);

	return true;
}

/** The order for access point `id` when it is its turn, else null; marks it taken. [order, changed] */
function to_send(q, id, now) {
	const c = current(q);

	if (!c || c.id != id || (q.cancel && c.state == 'waiting'))
		return [null, false];

	// Sent until it says how it went: a reply may be lost, or the access point restart.
	if (c.state != 'waiting')
		return [c.order, false];

	c.state = 'sent';
	c.since = now;

	return [c.order, true];
}

/** Access point `id` was removed: its key is gone, so nothing more will come from it. */
function forget(q, id, now) {
	const c = current(q);

	if (!c)
		return false;

	if (c.id == id) {
		fail(q, c, 'removed');
		return true;
	}

	for (let i in q.items)
		if (i.id == id && i.state == 'waiting') {
			i.state = 'skipped';
			return true;
		}

	return false;
}

/** The queue as shown: never the orders' ids. */
function view(q) {
	return q ? {
		at: q.at,
		state: q.end ?? (q.cancel ? 'stopping' : 'running'),
		items: map(q.items, (i) => ({
			id: i.id, name: i.name, state: i.state,
			...(i.error ? { error: i.error } : {}), ...(i.version ? { version: i.version } : {}),
		})),
	} : null;
}

/** Field errors of `updatesStart`, or null. `peers`: { id: { ready, away } }. */
function start_errors(ids, peers) {
	if (type(ids) != 'array' || !length(ids))
		return { ids: 'required' };

	for (let i, id in ids) {
		const p = type(id) == 'string' ? peers[id] : null;

		if (!p)
			return { ids: 'not-found' };

		if (index(ids, id) != i)
			return { ids: 'exists' };

		if (p.ready != 'on')
			return { ids: p.ready };

		if (p.away)
			return { ids: 'away' };
	}

	return null;
}

/* ── access point ────────────────────────────────────────────────────── */

/** What goes in a request ({ v, on, o? }), or null without a known version. */
function report(version, on, job) {
	if (!version)
		return null;

	const out = { v: version, on: on === true };

	if (job)
		out.o = { id: job.id, s: job.s, ...(job.e ? { e: job.e } : {}) };

	return out;
}

/** A new order: { id, s, step } to run, or refused at once when the switch is off here. */
function take(id, on) {
	return on === true ? { id, s: 'running', step: 'lists' } : { id, s: 'failed', e: 'off' };
}

function end(job, s, e) {
	job.s = s;
	delete job.step;
	delete job.job;

	if (e)
		job.e = e;

	return false;
}

/**
 * One step of the self-update of this access point; true when there may be another right away, false when
 * it ended or must wait for the next minute. `io`: what #225's screen does, and nothing else:
 *   update()   starts `apk update`: a job id, or null (another package job runs: later)
 *   self()     orbo.packages self, or null (later)
 *   idle()     no change waits for Keep here
 *   upgrade()  starts `apk upgrade orbo`: a job id, null (later), or false (refused: no room, or apk's reason)
 *   wait(id)   'running', 'done', 'failed', 'gone' (no such job) or null (rpcd does not answer: later)
 *   version()  the version installed now
 */
function advance(job, io) {
	switch (job.step) {
	case 'lists':
		job.job = io.update();

		if (job.job == null)
			return false;

		job.step = 'fetching';
		return true;

	case 'fetching': {
		const r = io.wait(job.job);

		if (r == null || r == 'running')
			return false;

		job.lists = r == 'done';
		job.step = 'choose';
		return true;
	}

	case 'choose': {
		const s = io.self();

		if (!s)
			return false;

		if (!s.feed || !s.key)
			return end(job, 'failed', 'feed');

		// One feed that does not answer fails the update of the lists, not of the others.
		if (!s.available)
			return job.lists ? end(job, 'done') : end(job, 'failed', 'lists');

		// The upgrade restarts rpcd: not under a change that waits for Keep.
		if (!io.idle())
			return false;

		const id = io.upgrade();

		if (id === false)
			return end(job, 'failed', 'refused');

		if (id == null)
			return false;

		job.from = s.installed;
		job.job = id;
		job.step = 'installing';

		// Looked at in the next minute, by the new version of this script.
		return false;
	}

	case 'installing': {
		const r = io.wait(job.job);

		if (r == null || r == 'running')
			return false;

		return r != 'failed' && io.version() != job.from ? end(job, 'done') : end(job, 'failed', 'install');
	}
	}

	return end(job, 'failed', 'install');
}

export {
	FILE, PICKUP, FINISH, OLD_AFTER,
	is_id, compare, installed,
	clean, note, readiness, start, current, settle, heard, to_send, forget, view, start_errors,
	report, take, advance
};
