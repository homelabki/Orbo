#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/firmware.uc`, exit 0 = pass.
//
// orbo.firmware (#252) against the real rpcd, ucode-mod-uclient and sysupgrade, with a local
// stand-in for the Attended Sysupgrade server (uhttpd on 127.0.0.1, static JSON plus a test-only
// CGI for /api/v1/build, set through attendedsysupgrade.server.url): a check reads the overview,
// the profile and the package indexes; a build posts the request (absolute package list, the
// first-boot reinstall of Orbo), follows it from queued to done, downloads the image into
// orbo.system's upload slot, checks its sha256 and runs `sysupgrade -T` (which refuses the fake
// image). Nothing is flashed. cancel forgets the result and the image.

import * as ubus from 'ubus';
import { readfile, writefile, popen, mkdir, chmod, unlink, stat } from 'fs';

const conn = ubus.connect();
const PORT = 18252;
const WWW = '/tmp/orbo-asu-test';
const BASE = `http://127.0.0.1:${PORT}`;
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
	const r = conn.call('orbo.firmware', method, args ?? {});
	return [conn.error(true) ?? 0, r];
}

function wait_state(want, secs) {
	let st = null;

	for (let i = 0; i < secs * 2; i++) {
		st = api('status')[1];

		if (index(want, st?.state) >= 0)
			return st;

		sleep(500);
	}

	return st;
}

function mkdirs(path) {
	sh(`mkdir -p '${path}'`);
}

/* ── the object ──────────────────────────────────────────────────────── */

let res = api('status');
const board = conn.call('system', 'board', {});

check('status answers with the running firmware', res[0] == 0 && res[1]?.state == 'idle' && res[1]?.current?.version == board?.release?.version && res[1]?.ram_max > 0, res);
check('ucode-mod-uclient is installed', stat('/usr/lib/ucode/uclient.so') != null);
check('the runner is installed', stat('/usr/libexec/orbo-asu') != null);
check('build needs a version', api('build', {})[0] == 2);
check('a bad version is refused', api('check', { version: "1'; reboot" })[0] == 2);

/* ── a local stand-in for the server ─────────────────────────────────── */

const rel = board.release;
const version = rel.version;
const snap = index(version, 'SNAPSHOT') >= 0;
const branch = version == 'SNAPSHOT' ? 'SNAPSHOT' : match(version, /^([0-9]+\.[0-9]+)/)[1];
const path = version == 'SNAPSHOT' ? 'snapshots' : `releases/${version}`;
const fs = board.rootfs_type ?? 'squashfs';
const arch = trim(sh(". /etc/os-release; echo \"$OPENWRT_ARCH\"")) || 'aarch64_generic';
const image = sprintf('%65536s', 'not a firmware image');

mkdirs(`${WWW}/store/b1`);
writefile(`${WWW}/store/b1/test-sysupgrade.bin`, image);

const sha = substr(sh(`sha256sum ${WWW}/store/b1/test-sysupgrade.bin`), 0, 64);
const installed = {};

for (let l in split(readfile('/lib/apk/db/installed') ?? '', '\n'))
	if (substr(l, 0, 2) == 'P:')
		installed[substr(l, 2)] = '1';

mkdirs(`${WWW}/json/v1/${path}/packages`);
mkdirs(`${WWW}/json/v1/${path}/targets/${rel.target}`);
mkdirs(`${WWW}/${path}/targets/${rel.target}`);
mkdirs(`${WWW}/api/v1`);

writefile(`${WWW}/json/v1/overview.json`, sprintf('%J', {
	upstream_url: BASE,
	server: { allow_defaults: true, repository_allow_list: [] },
	branches: { [branch]: { path: version == 'SNAPSHOT' ? 'snapshots' : 'releases/{version}', enabled: true, snapshot: version == 'SNAPSHOT',
		versions: [version], targets: { [rel.target]: arch } } },
}));
writefile(`${WWW}/${path}/targets/${rel.target}/profiles.json`, sprintf('%J', {
	arch_packages: arch, version_code: 'r99999-0000000000', default_packages: [],
	profiles: { generic: { device_packages: [], supported_devices: [board.board_name],
		images: [{ filesystem: fs, type: 'sysupgrade', name: 'test-sysupgrade.bin', size: length(image), sha256: sha }] } },
}));
writefile(`${WWW}/json/v1/${path}/packages/${arch}-index.json`, sprintf('%J', installed));
writefile(`${WWW}/json/v1/${path}/targets/${rel.target}/index.json`, sprintf('%J', { architecture: arch, packages: {} }));
const DONE = sprintf('%J', { status: 200, detail: 'done', request_hash: 'h252', bin_dir: 'b1', version_number: version, version_code: 'r99999-0000000000',
	images: [{ filesystem: fs, type: 'sysupgrade', name: 'test-sysupgrade.bin', size: length(image), sha256: sha }], manifest: {} });

// Test-only CGI: POST saves the request and answers "queued"; GET …/build/h252 answers "done".
writefile(`${WWW}/api/v1/build`, `#!/bin/sh
echo "Content-Type: application/json"
if [ "$REQUEST_METHOD" = POST ]; then
	if [ -n "$CONTENT_LENGTH" ]; then head -c "$CONTENT_LENGTH"; else timeout 10 cat; fi >${WWW}/posted.json 2>/dev/null
	echo "Status: 202 Accepted"
	echo
	echo '{"status":202,"detail":"queued","queue_position":1,"request_hash":"h252"}'
else
	echo "Status: 200 OK"
	echo
	cat ${WWW}/done.json
fi
`);
writefile(`${WWW}/done.json`, DONE);
chmod(`${WWW}/api/v1/build`, 0755);

sh(`uhttpd -p 127.0.0.1:${PORT} -h ${WWW} -x /api 2>&1`);
sleep(1000);
check('the stand-in server answers', index(sh(`uclient-fetch -q -O - ${BASE}/json/v1/overview.json 2>/dev/null`), 'upstream_url') >= 0);

// The runner reads the first `server` section (like owut): put ours there alone, restore afterwards.
const saved = readfile('/etc/config/attendedsysupgrade');

writefile('/etc/config/attendedsysupgrade', `config server 'server'\n\toption url '${BASE}'\n`);

/* ── check ───────────────────────────────────────────────────────────── */

res = api('check');
check('check starts', res[0] == 0 && res[1]?.state == 'checking', res);

let st = wait_state(['checked', 'failed'], 60);
const p = st?.plan;

check('check reads the server: version, profile, image, packages', st?.state == 'checked' && p?.version == version && p?.profile == 'generic'
	&& p?.image == 'test-sysupgrade.bin' && length(p?.packages) > 10 && index(p?.packages, 'orbo') < 0 && p?.server == BASE, st);
check('Orbo is reinstalled after the upgrade, its dependencies built in', index(p?.reinstall ?? [], 'orbo') >= 0 && index(p?.packages ?? [], 'uhttpd-mod-ubus') >= 0, p);

/* ── build ───────────────────────────────────────────────────────────── */

res = api('build', { version });
check('build starts', res[0] == 0, res);
st = wait_state(['ready', 'failed'], 90);

check('build ends ready: downloaded, sha256 checked', st?.state == 'ready' && st?.image?.sha256 == sha && st?.image?.size == length(image), st);
check('sysupgrade -T refuses the fake image', st?.image?.check?.ok === false && length(st?.image?.check?.messages) > 0, st?.image);

// uhttpd hands a chunked request body to a CGI only in part, if at all: check it when it came
// whole (router/tests/unit/firmware.test.uc checks the body in any case).
let posted = null;

try {
	posted = json(readfile(`${WWW}/posted.json`) ?? 'null');
}
catch (e) {
	posted = null;
}

if (posted != null)
	check('the request: absolute list, profile, file system, Orbo reinstalled at first boot', posted?.diff_packages === true && posted?.profile == 'generic'
		&& posted?.filesystem == fs && index(posted?.packages ?? [], 'rpcd') >= 0 && index(posted?.defaults ?? '', 'apk add orbo') > 0, posted);
else
	printf('note the CGI did not get the whole request body (%d bytes)\n', length(readfile(`${WWW}/posted.json`) ?? ''));

const sys = conn.call('orbo.system', 'status', {});

check('the image is in orbo.system\'s upload slot, marked as built', sys?.upload?.kind == 'firmware' && sys?.upload?.state == 'complete'
	&& sys?.upload?.source == 'asu' && sys?.upload?.sha256 == sha, sys?.upload);
check('sysupgrade refuses it (the check failed)', conn.call('orbo.system', 'sysupgrade', {}) == null && conn.error(true) != 0);

/* ── cancel ──────────────────────────────────────────────────────────── */

res = api('cancel');
check('cancel forgets the result and the image', res[1]?.state == 'idle' && conn.call('orbo.system', 'status', {})?.upload == null, res);

/* ── cleanup ─────────────────────────────────────────────────────────── */

sh(`kill $(pgrep -f 'uhttpd -p 127.0.0.1:${PORT}') 2>/dev/null; rm -rf ${WWW}`);
if (saved != null)
	writefile('/etc/config/attendedsysupgrade', saved);
else
	unlink('/etc/config/attendedsysupgrade');

exit(failures ? 1 : 0);
