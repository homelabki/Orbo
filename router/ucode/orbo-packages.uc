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
import { pkgjobs } from 'orbo.pkgjobs';
import * as R from 'orbo.rpc';
import { files, sh_quote } from 'orbo.files';

const F = files({ readfile, open, rename, popen });
const load = F.load, save = F.save, run = F.run;

const DIR = getenv('ORBO_PACKAGES_DIR') ?? P.DIR;
const ROOT = getenv('ORBO_ROOT') ?? '';
const APK = '/usr/bin/apk';
const UPGRADABLE_TTL = 60;
const SIZES_TTL = 600;

const fail = R.fail;
const guard = R.guard('orbo.packages');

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

function feeds() {
	const texts = [readfile(`${ROOT}/etc/apk/repositories`)];

	for (let f in sort(lsdir(`${ROOT}/etc/apk/repositories.d`) ?? []))
		if (match(f, /\.list$/))
			push(texts, readfile(`${ROOT}/etc/apk/repositories.d/${f}`));

	return P.parse_feeds(texts);
}

const J = pkgjobs({ readfile, open, rename, popen, mkdir, unlink, stat, lsdir, readlink, realpath }, { dir: DIR, root: ROOT });
const flash = J.flash, lists_at = J.lists_at, quote_all = J.quote_all, estimate_for = J.estimate;
const job_view = J.view, running_job = J.running, last_job = J.last, start_job = J.start;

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
 * Flash each missing feature needs with its dependencies, cached: { sizes, unavailable }.
 * unavailable: features that are not in the configured feeds (tailscale #209).
 */
function feature_sizes(d) {
	const c = load(`${DIR}/sizes.json`);

	if (c != null && time() - c.at < SIZES_TTL)
		return { sizes: c.sizes ?? {}, unavailable: c.unavailable ?? {} };

	const wanted = [], direct = {}, deep = {};

	for (let f in P.FEATURES) {
		// #310: what install adds (orbo-ttyd next to OpenWrt's ttyd).
		const pk = P.install_packages(f, d), pkgs = filter(pk.packages, (p) => d[p] == null);

		if (!length(pkgs))
			continue;

		push(wanted, { id: f.id, packages: pkgs, replaces: pk.replaces });

		for (let p in pkgs) {
			direct[p] = true;

			// A build that replaces another one (mesh, TLS) cannot be solved together with the rest.
			if (!pk.args)
				deep[p] = true;
		}
	}

	const query = (names, args) => length(names)
		? P.parse_query(run(`${APK} query --available ${args} ${quote_all(names)} 2>/dev/null`)[0]) : [];
	const have = query(keys(direct), '--format json --fields name,installed-size');
	const tree = query(filter(map(have, (p) => p.name), (n) => deep[n]), '--recursive --format json --fields name,installed-size,depends,provides');
	const costs = P.feature_costs(wanted, d, have, tree), sizes = costs.sizes, unavailable = costs.unavailable;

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

		const r = run(`${APK} list -v --available ${sh_quote(`*${q}*`)} 2>/dev/null`);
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

	const r = run(`sha256sum ${sh_quote(tmp)} 2>/dev/null`);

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

/* router packages (#403) */
/** What is still to install, and how that goes. */
function m_wanted(req) {
	return P.want_view(P.want_of(load(`${ROOT}${P.WANT_FILE}`)), load(`${DIR}/wanted.json`), running_job());
}

/** Sets the features to install when there is Internet (now if there is); [] gives up on them. */
function m_want(req, args) {
	const ids = args.features;

	if (type(ids) != 'array')
		return fail(req, 'invalid', 'features must be a list', { features: 'required' });

	for (let i, id in ids)
		if (!(id in P.ROUTER_FEATURES))
			return fail(req, 'invalid', `Unknown router feature "${id}"`, { [`features.${i}`]: 'unknown' });

	if (!J.want(ids, 'setup', db()))
		return fail(req, 'unknown', `cannot write ${P.WANT_FILE}`);

	return m_wanted(req);
}
/* /router packages (#403) */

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
		// router packages (#403)
		wanted: { args: {}, call: guard(m_wanted) },
		want: { args: { features: [] }, call: guard(m_want) },
	},
};
