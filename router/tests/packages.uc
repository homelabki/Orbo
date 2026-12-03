#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed, feeds reachable): `ucode /path/to/packages.uc`,
// exit 0 = pass.
//
// orbo.packages (#68) against the real apk: status (counts, flash, feeds), the installed list
// with Orbo and its dependencies protected, search in the feeds, a real install and removal of a
// small package (fping) as detached jobs with progress, refusals (unknown package, removing orbo,
// a second job while one runs). The flash check itself is unit-tested (tests/unit/packages.test.uc).

import * as ubus from 'ubus';
import { popen } from 'fs';

const conn = ubus.connect();
const PKG = 'fping';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function api(method, args) {
	const r = conn.call('orbo.packages', method, args ?? {});
	return [conn.error(true) ?? 0, r];
}

/** Polls a job until it ends (or `secs` pass); returns its last view. */
function wait_job(id, secs) {
	let v = null;

	for (let i = 0; i < secs; i++) {
		v = api('job', { id })[1];

		if (v?.state != 'running')
			break;

		sh('sleep 1');
	}

	return v;
}

function installed(name) {
	const l = api('list', { query: name, limit: 200 })[1];

	return length(filter(l?.packages ?? [], (p) => p.name == name)) > 0;
}

/* ── status, lists ───────────────────────────────────────────────────── */

let res = api('status');
let st = res[1];

check('status answers', res[0] == 0 && st?.installed > 20 && st?.flash?.free > 0, res);
check('feeds are listed', length(filter(st?.feeds ?? [], (f) => f.name == 'core' || f.name == 'base')) > 0, [st?.feeds, sh('cat /etc/apk/repositories.d/*.list 2>&1')]);
check('orbo_feed says whether the Orbo feed is configured', type(st?.orbo_feed) == 'bool', st);

res = api('list', {});
const orbo = filter(res[1]?.packages ?? [], (p) => p.name == 'orbo')[0] ?? filter(api('list', { query: 'orbo' })[1]?.packages ?? [], (p) => p.name == 'orbo')[0];
check('orbo is listed as in use', orbo?.blocked == 'in-use' && length(orbo?.version) > 0, [orbo, substr(sh('head -c 600 /lib/apk/db/installed'), 0, 600)]);

const mw = filter(api('list', { query: 'mwan3' })[1]?.packages ?? [], (p) => p.name == 'mwan3')[0];
check('a dependency of orbo cannot be removed', mw?.blocked == 'required', mw);

res = api('features');
const feat = {};
for (let f in res[1]?.features ?? []) feat[f.id] = f;
check('features: mwan3, sqm and wireguard installed', feat.mwan3?.installed && feat.sqm?.installed && feat.wireguard?.installed, res);

res = api('list', { filter: 'available', query: PKG });
const found = filter(res[1]?.packages ?? [], (p) => p.name == PKG)[0];
check(`search finds ${PKG} in the feeds`, res[0] == 0 && found?.installed === false && length(found?.version) > 0, [res, sh(`apk list -v --available '*${PKG}*' 2>&1 | head -5`)]);

/* install space (#210) */
res = api('estimate', { packages: [PKG] });
check(`estimate sizes ${PKG} against the flash`, res[0] == 0 && index(res[1]?.install ?? [], PKG) >= 0 && res[1]?.needed > 0 && res[1]?.total > 0 && type(res[1]?.percent_after) == 'int' && res[1]?.fits === true, [res, sh(`apk add --simulate -v ${PKG} 2>&1`)]);
res = api('estimate', { feature: 'mwan3' });
check('estimate of an installed feature adds nothing', res[0] == 0 && length(res[1]?.install ?? [1]) == 0, res);
/* /install space (#210) */

/* ── refusals ────────────────────────────────────────────────────────── */

res = api('add', { packages: ['orbo-no-such-package'] });
// Over a local ubus connection a non-zero status comes without the error body (the HTTP path has it).
check('an unknown package is refused', res[0] == 2, res);

res = api('remove', { packages: ['orbo'] });
check('removing orbo is refused', res[0] == 2, res);

/* ── install and remove ──────────────────────────────────────────────── */

res = api('add', { packages: [PKG] });
check(`add ${PKG} starts a job`, res[0] == 0 && res[1]?.state == 'running' && res[1]?.action == 'add', [res, sh(`apk add --simulate -v ${PKG} 2>&1`)]);

const id = res[1]?.id;
const second = api('update');
check('a second job is refused while one runs', second[0] == 9, second);

let v = wait_job(id, 120);
check(`the add job finishes`, v?.state == 'done' && v?.progress == 1, v);
check(`${PKG} is installed`, installed(PKG), sh(`apk list --installed ${PKG} 2>&1`));
check(`${PKG} counts as added by the user`, filter(api('list', { query: PKG })[1]?.packages ?? [], (p) => p.name == PKG)[0]?.blocked == null);

res = api('remove', { packages: [PKG] });
check(`remove ${PKG} starts a job`, res[0] == 0 && res[1]?.action == 'remove', res);
v = wait_job(res[1]?.id, 60);
check('the remove job finishes', v?.state == 'done', v);
check(`${PKG} is gone`, !installed(PKG), sh(`apk list --installed ${PKG} 2>&1`));

res = api('status');
check('status shows the last job', res[1]?.job?.id == v?.id && res[1]?.job?.state == 'done', res[1]?.job);

printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
