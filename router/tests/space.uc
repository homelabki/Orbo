#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/space.uc`, exit 0 = pass.
//
// install space (#251) against the real rpcd. The VM boots an ext4 root without an overlay and has a
// blank second disk (vdb, tests/integration/run.sh), so:
//   1. `space` has the documented shape: no overlay, extroot off and blocked `no-overlay`, the flash
//      report without MTD/UBI (or whatever the VM has) and no offer
//   2. useDrive / useFlash / stopExtra / removeVolume refuse with the documented errors; useDrive on
//      the blank disk is refused because there is no overlay, and nothing was started
//   3. /usr/libexec/orbo-space run by hand on vdb stops at `no-overlay`: the disk is still blank
//      (no file system signature written), fstab has no orbo_extroot section

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, access, readfile, writefile, unlink } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function note(msg) {
	printf('note %s\n', msg);
}

function sh(cmd) {
	const p = popen(cmd + ' 2>&1', 'r');
	const out = p.read('all');
	p.close();
	return out;
}

const s = conn.call('session', 'create', { timeout: 300 });
const sid = s.ubus_rpc_session;

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.storage', '*']] });

const storage = (method, args) => conn.call('orbo.storage', method, { ...(args ?? {}), ubus_rpc_session: sid });
// A plugin error reply only reaches the caller over /ubus (ubus drops the data of a non-zero status), so
// refusals are read through Orbo's uhttpd like the other integration tests do.
function http_call(method, args) {
	writefile('/tmp/orbo-space-req.json', sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, 'orbo.storage', method, args ?? {}] }));
	const p = popen("uclient-fetch -q -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-space-req.json http://127.0.0.1:8888/ubus 2>/dev/null", 'r');
	const out = p.read('all');
	p.close();
	unlink('/tmp/orbo-space-req.json');
	try { return json(out)?.result; } catch (e) { return out; }
}

const fields = (method, args) => {
	const r = http_call(method, args);

	return r?.[1]?.error?.fields ?? (r == null ? 'null reply' : r);
};

/* 1. space ───────────────────────────────────────────────────────────── */

const overlay = index(readfile('/proc/mounts') ?? '', ' /overlay ') >= 0;
let sp = storage('space');

check('space: shape', type(sp?.extroot?.state) == 'string' && type(sp?.extroot?.revertable) == 'bool' &&
	type(sp?.flash?.parts) == 'array' && type(sp?.flash?.ubi) == 'array' && type(sp?.flash?.notes) == 'array' &&
	sp?.flash?.verdict in ['action', 'info', 'none'] && 'job' in sp, sp);
note(`space: ${sprintf('%J', sp)}`);

if (overlay) {
	note('this VM has an overlay: the refusal checks below are skipped');
}
else {
	check('space: no overlay', sp?.overlay == null && sp?.extroot?.state == 'off' && sp?.extroot?.blocked == 'no-overlay', sp);
	check('space: no offer without an overlay', sp?.flash?.offer == null && 'no-overlay' in sp?.flash?.notes, sp?.flash);
}

for (let p in sp?.flash?.parts ?? [])
	if (p.role == 'boot' || p.role == 'calibration')
		check(`flash: ${p.name} is never offered`, p.in_use === true, p);

/* 2. refusals ────────────────────────────────────────────────────────── */

const st = storage('status');
const vdb = filter(st?.drives ?? [], (d) => d.device == '/dev/vdb')[0];

check('status: the blank second disk is a drive', vdb != null, st?.drives);

let f = fields('useDrive', { device: '/dev/vdb' });
check('useDrive without confirm', f?.confirm == 'required', f);
check('useDrive with a bad name', fields('useDrive', { device: '/dev/vdb;reboot', confirm: '/dev/vdb;reboot' })?.device == 'bad-value');

if (!overlay) {
	check('useDrive: no overlay to move', fields('useDrive', { device: '/dev/vdb', confirm: '/dev/vdb' })?.overlay == 'not-supported');
	check('useFlash: no overlay to move', fields('useFlash', { size: 64 * 1024 * 1024 })?.overlay == 'not-supported');
}

check('stopExtra: nothing to turn off', fields('stopExtra')?.extroot == 'off');
check('removeVolume: no Orbo volume', fields('removeVolume')?.volume == 'not-found');
check('no job was started', storage('space')?.job == null);

/* 3. the job itself refuses without an overlay, before touching the disk ─ */

if (!overlay && vdb) {
	const before = sh('dd if=/dev/vdb bs=4096 count=1 2>/dev/null | md5sum');

	sh('ORBO_SPACE_DIR=/tmp/orbo-space-test /usr/libexec/orbo-space drive /dev/vdb');

	let job = null;

	try { job = json(readfile('/tmp/orbo-space-test/job.json') ?? 'null'); } catch (e) {}

	check('orbo-space drive: stops at no-overlay', job?.state == 'failed' && job?.error == 'no-overlay', job);
	check('orbo-space drive: the disk is untouched', sh('dd if=/dev/vdb bs=4096 count=1 2>/dev/null | md5sum') == before);
	check('orbo-space drive: no fstab section', cursor().get('fstab', 'orbo_extroot') == null);
	check('orbo-space: usage on bad arguments', index(sh('/usr/libexec/orbo-space nope; echo rc=$?'), 'rc=2') >= 0);
	sh('rm -rf /tmp/orbo-space-test');
}

printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
