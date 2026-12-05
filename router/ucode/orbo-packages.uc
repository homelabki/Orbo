// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.packages` (#20, #48, #68, docs/api.md): optional features,
// the installed packages, upgrades and search, and apk jobs (add, remove, upgrade, update lists).
//
// No daemon: a job is one apk command started detached (`sh -c … &`), writing its log, progress
// (`--progress-fd`) and exit code to /tmp/orbo/packages/jobs/<id>; `job` reads them back. One job
// at a time. Installs and upgrades are simulated first (`apk add --simulate -v`) and refused when
// the flash cannot take them.

'use strict';

import { readfile, open, rename, mkdir, unlink, popen, stat, lsdir, readlink, realpath } from 'fs';
import * as P from 'orbo.packages';
import { proc } from 'orbo.proc';

const Proc = proc({ readlink, lsdir, realpath });

const DIR = getenv('ORBO_PACKAGES_DIR') ?? P.DIR;
const JOBS = `${DIR}/jobs`;
const ROOT = getenv('ORBO_ROOT') ?? '';
const APK = '/usr/bin/apk';
const KEEP_JOBS = 5;
const UPGRADABLE_TTL = 60;
const SIZES_TTL = 600;

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

function fail(req, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	req.reply({ error }, STATUS[kind]);
	return null;
}

function guard(fn) {
	return (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			warn(`orbo.packages: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

function load(path) {
	try {
		return json(readfile(path) ?? 'null');
	}
	catch (e) {
		return null;
	}
}

function save(path, data) {
	const tmp = `${path}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(sprintf('%J', data));
	f.close();

	return rename(tmp, path);
}

/** [output, exit code] of a command. */
function run(cmd) {
	const p = popen(cmd, 'r');

	if (!p)
		return [null, -1];

	const out = p.read('all');

	return [out, p.close()];
}

function db() {
	return P.parse_installed(readfile(`${ROOT}/lib/apk/db/installed`));
}

function world() {
	return P.parse_world(readfile(`${ROOT}/etc/apk/world`));
}

/**
 * #270: drops a pin to a local file (`orbo><Q1…`) or an exact version for `names` from
 * /etc/apk/world, so `apk upgrade` can move them to the feed's version. True when it rewrote it.
 */
function unpin(names) {
	const path = `${ROOT}/etc/apk/world`;
	const text = P.unpin_world(readfile(path), names);

	if (text == null)
		return false;

	const tmp = `${path}.orbo-tmp`;
	const f = open(tmp, 'w', 0644);

	if (!f)
		return false;

	f.write(text);
	f.close();

	if (!rename(tmp, path)) {
		unlink(tmp);
		return false;
	}

	return true;
}

/** The image's own world (squashfs images); null on images without /rom. */
function rom_world() {
	const t = readfile(`${ROOT}/rom/etc/apk/world`);

	return t == null ? null : P.parse_world(t);
}

function flash() {
	for (let dir in ['/overlay', '/']) {
		const r = run(`df -k ${dir} 2>/dev/null`);
		const d = r[1] == 0 ? P.parse_df(r[0]) : null;

		if (d)
			return d;
	}

	return null;
}

function feeds() {
	const texts = [readfile(`${ROOT}/etc/apk/repositories`)];

	for (let f in sort(lsdir(`${ROOT}/etc/apk/repositories.d`) ?? []))
		if (match(f, /\.list$/))
			push(texts, readfile(`${ROOT}/etc/apk/repositories.d/${f}`));

	return P.parse_feeds(texts);
}

/** Newest time the package lists were fetched (apk's cache), or null. */
function lists_at() {
	let t = null;

	for (let dir in ['/var/cache/apk', '/etc/apk/cache'])
		for (let f in lsdir(`${ROOT}${dir}`) ?? []) {
			const s = match(f, /^APKINDEX\.|\.adb$/) ? stat(`${ROOT}${dir}/${f}`) : null;

			if (s && (t == null || s.mtime > t))
				t = s.mtime;
		}

	return t;
}

/* ── jobs ────────────────────────────────────────────────────────────── */

function job_dirs() {
	return sort(filter(lsdir(JOBS) ?? [], (n) => match(n, /^j[0-9]+$/)));
}

/**
 * The job's shell still runs (#241: by executable, not cmdline). The pid file holds the `sh -c` that
 * runs apk and then writes rc ($$), so the job counts as running until its exit code is written.
 */
function alive(dir) {
	return Proc.pid_running(trim(readfile(`${dir}/pid`) ?? ''), Proc.real('/bin/sh'));
}

function job_view(id) {
	const dir = `${JOBS}/${id}`;
	const meta = load(`${dir}/meta.json`);

	if (meta == null)
		return null;

	const rc = readfile(`${dir}/rc`);
	// No pid yet: the shell was just started.
	const live = rc == null && (readfile(`${dir}/pid`) == null ? time() - meta.started < 10 : alive(dir));

	return P.job_view(meta, rc == null ? null : +trim(rc), live, readfile(`${dir}/log`), readfile(`${dir}/progress`));
}

function running_job() {
	for (let id in job_dirs()) {
		const v = job_view(id);

		if (v?.state == 'running')
			return v;
	}

	return null;
}

function last_job() {
	const ids = job_dirs();

	return length(ids) ? job_view(ids[-1]) : null;
}

/** Starts `apk <args>` detached; returns the job view. */
function start_job(action, packages, args, after) {
	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);
	mkdir(JOBS, 0700);

	const ids = job_dirs();

	for (let i = 0; i < length(ids) - KEEP_JOBS + 1; i++)
		system(`rm -rf ${P.sh_quote(`${JOBS}/${ids[i]}`)}`);

	let n = time();

	while (stat(`${JOBS}/j${n}`))
		n++;

	const id = `j${n}`;
	const dir = `${JOBS}/${id}`;

	mkdir(dir, 0700);
	save(`${dir}/meta.json`, { id, action, packages, started: time() });
	unlink(`${DIR}/upgradable.json`);

	// mesh (#250): `after` runs once apk succeeded (`wifi` after a wpad swap); the job's code stays apk's.
	const cmd = `${APK} --progress-fd 3 ${args}${after ? ` && { ${after} >/dev/null 2>&1; true; }` : ''}`;

	system(`sh -c ${P.sh_quote(`echo $$ >"$0/pid"; ${cmd} 3>"$0/progress" >"$0/log" 2>&1; echo $? >"$0/rc"`)} ${P.sh_quote(dir)} </dev/null >/dev/null 2>&1 &`);

	return job_view(id);
}

function quote_all(names) {
	return join(' ', map(names, P.sh_quote));
}

/* install space (#210) */
/**
 * Simulates `apk <verb>` for `names` → [estimate, null] (P.estimate: what it adds, dependencies
 * included, against `df /overlay`) or [null, [kind, message, fields]] when apk refuses. The size is
 * apk's own "After this operation" figure (installed sizes from the feed index, new dependencies
 * and upgrades it pulls included); without it, `apk info -s` of the packages it would install.
 */
function estimate_for(verb, names) {
	const cmd = `${APK} ${verb} --simulate -v ${quote_all(names)} 2>&1`;
	let r = run(cmd);

	// #221: package lists live in RAM (/var/cache/apk) and are gone after a reboot until
	// `apk update`; then apk cannot find anything. Fetch them once and try again.
	if (r[1] != 0 && verb == 'add' && lists_at() == null) {
		run(`${APK} update 2>&1`);
		r = run(cmd);
	}

	if (r[1] != 0)
		return [null, ['invalid', P.apk_error(r[0]), { packages: 'not-found' }]];

	const sim = P.parse_simulate(r[0]);
	let needed = sim.delta;

	if (needed == null && length(sim.install)) {
		const i = run(`${APK} info -s ${quote_all(sim.install)} 2>/dev/null`);

		needed = i[1] == 0 ? P.parse_info_sizes(i[0]) : null;
	}

	return [P.estimate(needed, sim.install, flash()), null];
}
/* /install space (#210) */

/**
 * Simulates `apk add`/`upgrade` and checks the flash: null when fine, else [kind, message, fields].
 */
function space_check(verb, names) {
	const e = estimate_for(verb, names);

	if (e[1])
		return e[1];

	if (!e[0].fits)
		return ['invalid', sprintf('Not enough free flash: needs %d KiB, %d KiB free', int(e[0].needed * P.SPACE_MARGIN / 1024), int(e[0].free / 1024)), { packages: 'no-space' }];

	return null;
}

/* ── upgradable list (cached: it reads every feed index) ─────────────── */

function upgradable() {
	const c = load(`${DIR}/upgradable.json`);

	if (c != null && time() - c.at < UPGRADABLE_TTL)
		return c.list;

	const r = run(`${APK} list --upgradable 2>/dev/null`);
	const list = r[1] == 0 ? P.parse_upgradable(r[0]) : {};

	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);
	save(`${DIR}/upgradable.json`, { at: time(), list });

	return list;
}

/**
 * Installed size of each missing feature (simulated install), cached: { sizes, unavailable }.
 * unavailable: features apk refused to simulate (tailscale #209: not in the configured feeds).
 */
function feature_sizes(d) {
	const c = load(`${DIR}/sizes.json`);

	if (c != null && time() - c.at < SIZES_TTL)
		return { sizes: c.sizes ?? {}, unavailable: c.unavailable ?? {} };

	const sizes = {}, unavailable = {};

	for (let f in P.FEATURES) {
		// #310: what install adds (orbo-ttyd next to OpenWrt's ttyd).
		const pk = P.install_packages(f, d), pkgs = pk.packages;

		if (length(filter(pkgs, (p) => d[p] == null))) {
			const r = run(`${APK} add --simulate -v ${quote_all(pk.args ?? pkgs)} 2>/dev/null`);
			const s = r[1] == 0 ? P.parse_simulate(r[0]) : null;

			if (r[1] != 0)
				unavailable[f.id] = true;

			if (s?.delta != null && s.delta > 0)
				sizes[f.id] = s.delta;
		}
	}

	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);
	save(`${DIR}/sizes.json`, { at: time(), sizes, unavailable });

	return { sizes, unavailable };
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_features(req) {
	const d = db();
	const fs = feature_sizes(d);

	return { features: P.features(d, fs.sizes, fs.unavailable) };
}

function m_status(req) {
	const d = db(), w = world(), rw = rom_world();
	const up = upgradable();
	let user = 0, n = 0, updates = 0;

	for (let name, p in d) {
		n++;

		if (rw != null && index(w, name) >= 0 && index(rw, name) < 0)
			user++;

		if (up[name] && up[name] != p.version)
			updates++;
	}

	const fd = feeds();
	const out = { installed: n, upgradable: updates, flash: flash(), feeds: fd, orbo_feed: length(filter(fd, (f) => f.orbo)) > 0 };

	if (rw != null)
		out.user = user;

	const at = lists_at();

	if (at != null)
		out.lists_at = at;

	const job = running_job() ?? last_job();

	if (job)
		out.job = job;

	return out;
}

function m_list(req, args) {
	const f = args.filter || 'installed';
	const q = type(args.query) == 'string' ? lc(trim(args.query)) : '';
	const offset = args.offset || 0, limit = args.limit || 50;

	if (index(['installed', 'upgradable', 'available'], f) < 0)
		return fail(req, 'invalid', 'filter must be installed, upgradable or available', { filter: 'bad-value' });

	if (type(offset) != 'int' || offset < 0)
		return fail(req, 'invalid', 'bad offset', { offset: 'out-of-range' });

	if (type(limit) != 'int' || limit < 1 || limit > P.LIST_MAX)
		return fail(req, 'invalid', `limit must be 1..${P.LIST_MAX}`, { limit: 'out-of-range' });

	if (length(q) > 64 || !match(q, /^[a-z0-9._+ -]*$/))
		return fail(req, 'invalid', 'bad query', { query: 'bad-value' });

	const d = db(), w = world(), rw = rom_world();
	let list = [];

	if (f == 'available') {
		if (length(q) < 2)
			return fail(req, 'invalid', 'search needs at least 2 characters', { query: 'required' });

		const r = run(`${APK} list -v --available ${P.sh_quote(`*${q}*`)} 2>/dev/null`);
		const seen = {};

		for (let p in P.parse_list(r[0])) {
			if (seen[p.name])
				continue;

			seen[p.name] = true;

			if (d[p.name])
				push(list, P.view_package(p.name, d, w, rw, { [p.name]: p.version }));
			else
				push(list, { name: p.name, version: p.version, installed: false, ...(p.description ? { description: p.description } : {}) });
		}
	}
	else {
		const up = upgradable();

		for (let name in sort(keys(d))) {
			if (f == 'upgradable' && !(up[name] && up[name] != d[name].version))
				continue;

			if (q != '' && index(lc(name), q) < 0 && index(lc(d[name].description ?? ''), q) < 0)
				continue;

			push(list, P.view_package(name, d, w, rw, up));
		}
	}

	return { total: length(list), packages: slice(list, offset, offset + limit) };
}

function busy(req) {
	const j = running_job();

	if (j) {
		fail(req, 'conflict', `a package job is running (${j.id})`);
		return true;
	}

	return false;
}

function m_install(req, args) {
	const f = P.feature(args.feature);

	if (!f)
		return fail(req, 'invalid', `Unknown feature "${args.feature}"`, { feature: 'unknown' });

	// Already installed: apk add is a quick no-op job, like the mock's.
	if (busy(req))
		return;

	// tailscale (#209): Orbo's slim build (the stock package when that one is installed).
	// #310: the Terminal adds orbo-ttyd even next to OpenWrt's ttyd.
	const pk = P.install_packages(f, db()), pkgs = pk.packages;
	// mesh (#250): `args` also names the packages it replaces (`!wpad-basic-mbedtls`).
	const bad = space_check('add', pk.args ?? pkgs);

	if (bad)
		return fail(req, bad[0], bad[1], { feature: bad[2].packages });

	unlink(`${DIR}/sizes.json`);
	// apps (#78): some features are added without their package scripts (FEATURES no_scripts).
	return start_job('install', pkgs, `add ${f.no_scripts ? '--no-scripts ' : P.apk_flags(pkgs)}${quote_all(pk.args ?? pkgs)}`, f.after);
}

function m_add(req, args) {
	const bad = P.names_issues(args.packages);

	if (length(bad))
		return fail(req, 'invalid', 'bad package list', bad);

	if (busy(req))
		return;

	const sp = space_check('add', args.packages);

	if (sp)
		return fail(req, ...sp);

	unlink(`${DIR}/sizes.json`);
	return start_job('add', args.packages, `add ${P.apk_flags(args.packages)}${quote_all(args.packages)}`);
}

function m_remove(req, args) {
	const bad = P.names_issues(args.packages);

	if (length(bad))
		return fail(req, 'invalid', 'bad package list', bad);

	const d = db(), w = world();

	for (let i, n in args.packages) {
		if (d[n] == null)
			return fail(req, 'invalid', `${n} is not installed`, { [`packages.${i}`]: 'not-found' });

		const why = P.removal_block(n, d, w);

		if (why)
			return fail(req, 'invalid', `${n} cannot be removed (${why})`, { [`packages.${i}`]: 'not-allowed' });
	}

	if (busy(req))
		return;

	unlink(`${DIR}/sizes.json`);
	return start_job('remove', args.packages, `del ${quote_all(args.packages)}`);
}

function m_upgrade(req, args) {
	const list = args.packages ?? [];
	const bad = P.names_issues(list, true);

	if (length(bad))
		return fail(req, 'invalid', 'bad package list', bad);

	if (busy(req))
		return;

	unpin(list);

	const sp = space_check('upgrade', list);

	if (sp)
		return fail(req, ...sp);

	return start_job('upgrade', list, `upgrade ${quote_all(list)}`);
}

function m_update(req) {
	if (busy(req))
		return;

	// tailscale (#209): a feed added or refreshed may now have a feature's package.
	unlink(`${DIR}/sizes.json`);
	return start_job('update', [], 'update');
}

/* self-update (#225) */

/** SHA-256 of the installed Orbo key's DER form (what docs/install.md has users check), or null. */
function key_fingerprint(pem) {
	const der = P.pem_der(pem);

	if (der == null)
		return null;

	mkdir('/tmp/orbo', 0700);
	mkdir(DIR, 0700);

	const tmp = `${DIR}/orbo-key.der`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return null;

	f.write(der);
	f.close();

	const r = run(`sha256sum ${P.sh_quote(tmp)} 2>/dev/null`);

	unlink(tmp);

	return r[1] == 0 ? P.parse_sha256(r[0]) : null;
}

function m_self(req) {
	// #270: installed from a copied .apk, Orbo is pinned to that file and would always look up to date.
	unpin(['orbo', 'orbo-tailscale', 'orbo-ttyd']);

	// Not the cached upgradable list: right after "Check for updates" it must read the new index.
	const r = run(`${APK} list --upgradable orbo 2>/dev/null`);
	const up = r[1] == 0 ? P.parse_upgradable(r[0]) : {};
	const pem = readfile(`${ROOT}${P.ORBO_KEY}`);

	return P.self_view(db(), up, feeds(), pem != null, pem != null ? key_fingerprint(pem) : null, lists_at(), running_job() ?? last_job());
}

/* install space (#210) */
function m_estimate(req, args) {
	let names = args.packages;

	if (args.feature) {
		const f = P.feature(args.feature);

		if (!f)
			return fail(req, 'invalid', `Unknown feature "${args.feature}"`, { feature: 'unknown' });

		// tailscale (#209): the variant install would add (#310: orbo-ttyd next to OpenWrt's ttyd).
		const pk = P.install_packages(f, db());

		names = pk.args ?? pk.packages;
	}
	else {
		const bad = P.names_issues(names);

		if (length(bad))
			return fail(req, 'invalid', 'bad package list', bad);
	}

	const e = estimate_for('add', names);

	if (e[1])
		return fail(req, ...e[1]);

	return e[0];
}
/* /install space (#210) */

function m_job(req, args) {
	if (type(args.id) != 'string' || !match(args.id, /^j[0-9]+$/))
		return fail(req, 'invalid', 'bad job id', { id: 'bad-value' });

	const v = job_view(args.id);

	if (!v)
		return fail(req, 'not-found', `Job "${args.id}" not found`, { id: 'not-found' });

	return v;
}

return {
	'orbo.packages': {
		features: { args: {}, call: guard(m_features) },
		status: { args: {}, call: guard(m_status) },
		list: { args: { filter: '', query: '', offset: 0, limit: 0 }, call: guard(m_list) },
		install: { args: { feature: '' }, call: guard(m_install) },
		add: { args: { packages: [] }, call: guard(m_add) },
		remove: { args: { packages: [] }, call: guard(m_remove) },
		upgrade: { args: { packages: [] }, call: guard(m_upgrade) },
		update: { args: {}, call: guard(m_update) },
		job: { args: { id: '' }, call: guard(m_job) },
		// self-update (#225)
		self: { args: {}, call: guard(m_self) },
		// install space (#210)
		estimate: { args: { feature: '', packages: [] }, call: guard(m_estimate) },
	},
};
