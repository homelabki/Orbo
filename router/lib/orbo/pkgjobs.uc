// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// apk jobs, shared by the plugin (router/ucode/orbo-packages.uc) and the one-shot script
// (router/libexec/orbo-packages, #403): one detached apk command at a time, the flash check before an
// install, and the list of features to install once there is Internet (orbo.packages WANT_FILE).
//
// A library cannot import the dynamic fs module, so the caller passes it in (as for orbo.proc):
//   const J = pkgjobs(fs, { dir, root })
//   J.start(action, packages, args, after)  starts `apk <args>` → its view (docs/api.md, PackageJob)
//   J.view(id), J.running(), J.last()       a job's view, or null
//   J.estimate(verb, names)                 → [estimate, null] or [null, [kind, message, fields]]
//   J.flash(), J.lists_at()
//   J.want(ids, reason, db)                 wants features `ids` (those installed are left out), starts now
//   J.unwant()                              forgets the list and its cron line
// Installed as /usr/share/ucode/orbo/pkgjobs.uc, imported as 'orbo.pkgjobs'.

'use strict';

import * as P from 'orbo.packages';
import { proc } from 'orbo.proc';
import { files, sh_quote } from 'orbo.files';

const APK = '/usr/bin/apk';
const KEEP_JOBS = 5;
const CRONTAB = '/etc/crontabs/root';
const TICK = '/usr/libexec/orbo-packages tick';

function pkgjobs(fs, opts) {
	const DIR = opts.dir, ROOT = opts.root ?? '', JOBS = `${DIR}/jobs`;
	const F = files(fs), load = F.load, save = F.save, run = F.run;
	const Proc = proc(fs);

	function flash() {
		for (let dir in ['/overlay', '/']) {
			const r = run(`df -k ${dir} 2>/dev/null`);
			const d = r[1] == 0 ? P.parse_df(r[0]) : null;

			if (d)
				return d;
		}

		return null;
	}

	/** Newest time the package lists were fetched (apk's cache), or null. */
	function lists_at() {
		let t = null;

		for (let dir in ['/var/cache/apk', '/etc/apk/cache'])
			for (let f in fs.lsdir(`${ROOT}${dir}`) ?? []) {
				const s = match(f, /^APKINDEX\.|\.adb$/) ? fs.stat(`${ROOT}${dir}/${f}`) : null;

				if (s && (t == null || s.mtime > t))
					t = s.mtime;
			}

		return t;
	}

	function dirs() {
		return sort(filter(fs.lsdir(JOBS) ?? [], (n) => match(n, /^j[0-9]+$/)));
	}

	/**
	 * The job's shell still runs (#241: by executable, not cmdline). The pid file holds the `sh -c` that
	 * runs apk and then writes rc ($$), so the job counts as running until its exit code is written.
	 * Just started (#339: Proc.alive's grace), the pid file may not exist yet or be empty (`echo $$ >pid`
	 * creates it before writing).
	 */
	function alive(dir, started) {
		return Proc.alive(fs.readfile(`${dir}/pid`), Proc.real('/bin/sh'), started);
	}

	function view(id) {
		const dir = `${JOBS}/${id}`;
		const meta = load(`${dir}/meta.json`);

		if (meta == null)
			return null;

		const rc = fs.readfile(`${dir}/rc`);
		const live = rc == null && alive(dir, meta.started);

		return P.job_view(meta, rc == null ? null : +trim(rc), live, fs.readfile(`${dir}/log`), fs.readfile(`${dir}/progress`));
	}

	function running() {
		for (let id in dirs()) {
			const v = view(id);

			if (v?.state == 'running')
				return v;
		}

		return null;
	}

	function last() {
		const ids = dirs();

		return length(ids) ? view(ids[-1]) : null;
	}

	/** Starts `apk <args>` detached; returns the job view. */
	function start(action, packages, args, after) {
		fs.mkdir('/tmp/orbo', 0700);
		fs.mkdir(DIR, 0700);
		fs.mkdir(JOBS, 0700);

		const ids = dirs();

		for (let i = 0; i < length(ids) - KEEP_JOBS + 1; i++)
			system(`rm -rf ${sh_quote(`${JOBS}/${ids[i]}`)}`);

		let n = time();

		while (fs.stat(`${JOBS}/j${n}`))
			n++;

		const id = `j${n}`;
		const dir = `${JOBS}/${id}`;

		fs.mkdir(dir, 0700);
		save(`${dir}/meta.json`, { id, action, packages, started: time() });
		fs.unlink(`${DIR}/upgradable.json`);

		// mesh (#250): `after` runs once apk succeeded (`wifi` after a wpad swap); the job's code stays apk's.
		// The braces below matter: without them the redirections would only cover `after`, and apk stops
		// at once (exit 4, no log) because its progress descriptor is closed.
		const cmd = `${APK} --progress-fd 3 ${args}${after ? ` && { ${after} >/dev/null 2>&1; true; }` : ''}`;

		system(`sh -c ${sh_quote(`echo $$ >"$0/pid"; { ${cmd}; } 3>"$0/progress" >"$0/log" 2>&1; echo $? >"$0/rc"`)} ${sh_quote(dir)} </dev/null >/dev/null 2>&1 &`);

		return view(id);
	}

	function quote_all(names) {
		return join(' ', map(names, sh_quote));
	}

	/**
	 * Simulates `apk <verb>` for `names` → [estimate, null] (P.estimate: what it adds, dependencies
	 * included, against `df /overlay`) or [null, [kind, message, fields]] when apk refuses. The size is
	 * apk's own "After this operation" figure (installed sizes from the feed index, new dependencies
	 * and upgrades it pulls included); without it, `apk info -s` of the packages it would install.
	 */
	function estimate(verb, names) {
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

	/* ── features to install (#403) ──────────────────────────────────── */

	function cron(on) {
		const path = `${ROOT}${CRONTAB}`;
		const text = fs.readfile(path) ?? '';

		if ((index(text, TICK) >= 0) == on)
			return;

		const lines = filter(split(rtrim(text, '\n'), '\n'), (l) => index(l, TICK) < 0 && l != '');

		if (on)
			push(lines, `* * * * * ${TICK}`);

		fs.mkdir(`${ROOT}/etc/crontabs`, 0755);

		const f = fs.open(`${path}.orbo-tmp`, 'w', 0600);

		if (!f)
			return;

		f.write(length(lines) ? join('\n', lines) + '\n' : '');
		f.close();
		fs.rename(`${path}.orbo-tmp`, path);
		// busybox crond reads the crontabs when it starts.
		system('{ /etc/init.d/cron enable; /etc/init.d/cron restart; } >/dev/null 2>&1');
	}

	function unwant() {
		if (fs.stat(`${ROOT}${P.WANT_FILE}`))
			fs.unlink(`${ROOT}${P.WANT_FILE}`);

		fs.unlink(`${DIR}/wanted.json`);
		cron(false);
	}

	/** The list alone, without starting anything: true when it is stored. */
	function store(ids, reason) {
		const cur = P.want_of(load(`${ROOT}${P.WANT_FILE}`));

		if (!length(ids)) {
			unwant();
			return true;
		}

		// Written only when it changes: it lives on the flash.
		if (sprintf('%J', cur?.features) != sprintf('%J', filter(P.ROUTER_FEATURES, (id) => id in ids))) {
			fs.mkdir(`${ROOT}/etc/orbo`, 0700);

			if (!save(`${ROOT}${P.WANT_FILE}`, { features: ids, reason, at: time() }))
				return false;
		}

		cron(true);

		return true;
	}

	function want(ids, reason, db) {
		if (!store(P.missing_features(ids, db), reason))
			return false;

		fs.unlink(`${DIR}/wanted.json`);

		if (length(P.missing_features(ids, db)))
			system(`${TICK} now </dev/null >/dev/null 2>&1 &`);

		return true;
	}

	return { quote_all, flash, lists_at, view, running, last, start, estimate, store, want, unwant };
}

export { pkgjobs };
