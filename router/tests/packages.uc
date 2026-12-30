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
import { popen, readfile, access } from 'fs';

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

const dep = filter(api('list', { query: 'umdns' })[1]?.packages ?? [], (p) => p.name == 'umdns')[0];
check('a dependency of orbo cannot be removed', dep?.blocked == 'required', dep);
const mw = filter(api('list', { query: 'mwan3' })[1]?.packages ?? [], (p) => p.name == 'mwan3')[0];
check('a router package can be removed (#403)', mw?.installed && mw?.blocked == null, mw);

/* router packages (#403): tests/integration/run.sh installed them with `want` before these tests */
res = api('wanted');
check('wanted: nothing left to install', res[0] == 0 && res[1]?.state == 'none' && !length(res[1]?.features), res);
res = api('want', { features: ['mwan3', 'doh'] });
check('want: installed ones are not wanted', res[0] == 0 && res[1]?.state == 'none', res);
check('want: no cron line, no file', index(readfile('/etc/crontabs/root') ?? '', 'orbo-packages') < 0 && !access('/etc/orbo/packages.json'));
check('want: an unknown feature is refused', api('want', { features: ['nope'] })[0] == 2);

res = api('features');
const feat = {};
for (let f in res[1]?.features ?? []) feat[f.id] = f;
check('features: mwan3, sqm, wireguard and doh installed', feat.mwan3?.installed && feat.sqm?.installed && feat.wireguard?.installed && feat.doh?.installed, res);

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

/* ── self-update (#225): the package's feed and key, `self` ─────────────── */

const FEED = 'https://homelabki.github.io/Orbo/feed/packages.adb';
const FPR = 'f876b08371c8bb1748764e96b1ce3c40a749b2be8e055e29371907c106315710';
const list = sh('cat /etc/apk/repositories.d/orbo.list 2>&1');
const listed = length(filter(split(list, '\n'), (l) => trim(l) == FEED)) > 0;

check('the package installs /etc/apk/keys/orbo.pem', length(sh('cat /etc/apk/keys/orbo.pem 2>/dev/null')) > 0, sh('ls -l /etc/apk/keys/ 2>&1'));
// Commented out only when another list already has the feed (postinst).
check('the package installs /etc/apk/repositories.d/orbo.list with the feed',
	listed || (index(list, FEED) >= 0 && trim(sh(`grep -lsx '${FEED}' /etc/apk/repositories /etc/apk/repositories.d/*.list | grep -v orbo.list`)) != ''), list);

res = api('self');
check('self: installed version, feed and key', res[0] == 0 && length(res[1]?.installed) > 0 && res[1]?.feed === true && res[1]?.key === true, res);
check('self: fingerprint of the release key', res[1]?.fingerprint == FPR, [res[1]?.fingerprint, sh('sha256sum /etc/apk/keys/orbo.pem 2>&1')]);

// apk update with the package's feed: the index is fetched and its signature accepted (the VM has
// internet; when the OpenWrt feeds are not reachable either, only the files are checked).
const upd = sh('apk update 2>&1; echo "rc=$?"');
const orbo_err = filter(split(upd, '\n'), (l) => index(l, '/Orbo/feed/') >= 0 && match(l, /WARNING|ERROR|UNTRUSTED|unable/i));

if (length(orbo_err) || index(upd, 'rc=0') >= 0) {
	check('apk update accepts the Orbo feed (signed with the installed key)', !length(orbo_err) && index(upd, 'rc=0') >= 0, upd);
	check('apk lists orbo from the Orbo feed', match(sh('apk list --available orbo 2>&1'), /orbo-[0-9]/) != null, sh('apk list --available orbo 2>&1; apk policy orbo 2>&1'));
	res = api('self');
	check('self after apk update: no available version older or equal to the installed one', res[0] == 0 && res[1]?.available != res[1]?.installed, res);
}
else
	printf('note: apk update failed (no network?), feed fetch not checked\n%s\n', upd);

printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
