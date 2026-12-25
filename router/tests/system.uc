#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/system.uc`, exit 0 = pass.
//
// orbo.system (#66) against the real rpcd, sysupgrade and crond: the backup download (a real
// `sysupgrade -b` archive holding Orbo's config), Orbo's files in sysupgrade's keep list, the
// reboot schedule's crontab line, chunked uploads (a 48 KiB chunk through uhttpd's /ubus on 8888),
// the RAM limit, a backup restored from an upload through `orbo.wizard restore` (staged, then
// discarded), the image check refusing a file that is not firmware. Nothing is flashed, reset or
// rebooted: sysupgrade and the factory reset are only checked for their refusals.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { readfile, writefile, popen, unlink } from 'fs';

const conn = ubus.connect();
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
	const r = conn.call('orbo.system', method, args ?? {});
	return [conn.error(true) ?? 0, r];
}

function http_call(sid, object, method, args) {
	const body = sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args] });
	writefile('/tmp/orbo-system-req.json', body);
	const out = sh("uclient-fetch -q -T 60 -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-system-req.json http://127.0.0.1:8888/ubus 2>/dev/null");
	unlink('/tmp/orbo-system-req.json');
	try { return json(out); } catch (e) { return out; }
}

/** Uploads `data` in chunks of `n` base64 characters; returns the last reply. */
function upload(kind, data, n) {
	let r = api('uploadStart', { kind, size: length(data) });
	const step = int(n / 4) * 3;

	for (let off = 0; r[0] == 0 && off < length(data); off += step)
		r = api('uploadChunk', { offset: off, data: b64enc(substr(data, off, step)) });

	return r;
}

// Over a local ubus connection a non-zero status comes without the error body: check the codes.
/* ── temperature (#365): whatever the VM exposes, never an error ─────── */
{
	const r = api('sensors');

	check('sensors answers a list', r[0] == 0 && type(r[1]?.sensors) == 'array', r);
	check('every sensor has a sensible reading', !length(filter(r[1]?.sensors ?? [], (s) => !(s.c > -31 && s.c < 131) || !s.name || !s.level)), r[1]);
}

/* ── the object, status ──────────────────────────────────────────────── */

let rc, st, backup, sch, res;

res = api('status'); rc = res[0]; st = res[1];
const max = st?.upload_max;

check('status answers', rc == 0 && type(st?.upload_max) == 'int' && st.upload_max > 0 && st.chunk_max == 48 * 1024, [rc, st]);
check('no upload, reboot schedule off by default', st?.upload == null && st?.reboot?.enabled === false, st);

/* ── backup ──────────────────────────────────────────────────────────── */

res = api('backup'); rc = res[0]; backup = res[1];
check('backup returns a gzip archive', rc == 0 && backup?.size > 100 && match(backup?.name ?? '', /^backup-.*-[0-9]{4}-[0-9]{2}-[0-9]{2}\.tar\.gz$/), [rc, backup?.name, backup?.size]);

const raw = b64dec(backup?.data ?? '');
writefile('/tmp/orbo-system-backup.tar.gz', raw);

const listing = sh('tar -tzf /tmp/orbo-system-backup.tar.gz 2>/dev/null');
check('the backup holds /etc/config/orbo and the network config', index(listing, 'etc/config/orbo') >= 0 && index(listing, 'etc/config/network') >= 0, listing);
check('no backup left in /tmp', readfile('/tmp/orbo/system/backup.tar.gz') == null);

const keep = sh('sysupgrade -l 2>/dev/null');
check('sysupgrade keeps Orbo config and certificate', index(keep, '/etc/config/orbo') >= 0 && index(keep, '/etc/orbo/') >= 0, keep);
check('sysupgrade keeps the crontab', index(keep, '/etc/crontabs/root') >= 0, keep);

/* ── reboot schedule ─────────────────────────────────────────────────── */

res = api('setSchedule', { enabled: true, day: 'sun', time: '04:30' }); rc = res[0]; sch = res[1];
check('setSchedule on', rc == 0 && sch?.enabled && type(sch?.next) == 'int' && sch.next > time(), [rc, sch]);
check('one crontab line for the reboot', match(readfile('/etc/crontabs/root') ?? '', /\n?30 4 \* \* 0 sleep 70 && touch \/etc\/banner && reboot # orbo-reboot\n/), readfile('/etc/crontabs/root'));
check('orbo.reboot saved', cursor().get('orbo', 'reboot', 'enabled') == '1' && cursor().get('orbo', 'reboot', 'day') == 'sun');
check('crond runs', length(trim(sh('pidof crond'))) > 0);

res = api('setSchedule', { enabled: true, day: 'someday', time: '4' }); rc = res[0]; sch = res[1];
check('a bad schedule is refused', rc == 2, [rc, sch]);

api('setSchedule', { enabled: false, day: 'sun', time: '04:30' });
check('setSchedule off removes the line', index(readfile('/etc/crontabs/root') ?? '', 'orbo-reboot') < 0, readfile('/etc/crontabs/root'));

/* ── quick toggles (#204) ────────────────────────────────────────────── */

res = api('setQuick', { quick: ['adblock', 'pause:*'] }); rc = res[0];
check('setQuick saves orbo.main.quick', rc == 0 && join(",", cursor().get("orbo", "main", "quick") ?? []) == "adblock,pause:*", [rc, cursor().get('orbo', 'main', 'quick')]);
res = api('setQuick', { quick: ['wifi'] }); rc = res[0];
check('an unknown quick toggle is refused', rc == 2, res);
sh('uci -q delete orbo.main.quick; uci commit orbo');

/* ── uploads ─────────────────────────────────────────────────────────── */

// Well above `max`: free RAM moves between the status call and this one (page cache, other tests).
res = api('uploadStart', { kind: 'firmware', size: max + 256 * 1024 * 1024 }); rc = res[0]; st = res[1];
check('an upload larger than free RAM is refused', rc == 2, [rc, st]);

const s = conn.call('session', 'create', { timeout: 300 });
const sid = s.ubus_rpc_session;
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.system', '*']] });

const junk = sh('head -c 200000 /dev/urandom');
api('uploadStart', { kind: 'firmware', size: length(junk) });

const chunk = http_call(sid, 'orbo.system', 'uploadChunk', { offset: 0, data: b64enc(substr(junk, 0, 36864)) });
check('a 48 KiB chunk passes uhttpd-mod-ubus', chunk?.result?.[0] == 0 && chunk?.result?.[1]?.received == 36864, chunk);
conn.call('session', 'destroy', { ubus_rpc_session: sid });

let r = [0, null];
for (let off = 36864; r[0] == 0 && off < length(junk); off += 36864)
	r = api('uploadChunk', { offset: off, data: b64enc(substr(junk, off, 36864)) });

check('firmware upload completes with its SHA-256', r[0] == 0 && r[1]?.state == 'complete' && r[1]?.sha256 == substr(sh('sha256sum /tmp/orbo/system/upload'), 0, 64), r);

res = api('sysupgrade', {}); rc = res[0]; st = res[1];
check('sysupgrade refused before the check', rc == 9, [rc, st]);

res = api('firmwareCheck'); rc = res[0]; st = res[1];
check('random data fails the image check', rc == 0 && st?.check?.ok === false, [rc, st]);

res = api('sysupgrade', {}); rc = res[0]; st = res[1];
check('sysupgrade refused after a failed check', rc == 9, [rc, st]);

/* ── restore from an upload ──────────────────────────────────────────── */

r = upload('backup', raw, 40000);
check('backup upload completes', r[0] == 0 && r[1]?.state == 'complete' && r[1]?.kind == 'backup', r);

const ws = conn.call('session', 'create', { timeout: 300 });
const wsid = ws.ubus_rpc_session;
const objects = [];
for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
	push(objects, [c, 'read'], [c, 'write']);
conn.call('session', 'grant', { ubus_rpc_session: wsid, scope: 'uci', objects });

// Change something the backup restores, so the restore has a change to stage.
const host = cursor().get_first('system', 'system', 'hostname');
const sys = cursor();
sys.foreach('system', 'system', (x) => { sys.set('system', x['.name'], 'hostname', 'orbo-system-test'); return false; });
sys.commit('system');

const restored = conn.call('orbo.wizard', 'restore', { upload: true, ubus_rpc_session: wsid });
check('orbo.wizard restore stages the uploaded backup', restored?.status?.state == 'staged' && 'system' in (restored?.configs ?? []), restored ?? conn.error());
conn.call('orbo.apply', 'discard', { ubus_rpc_session: wsid });
conn.call('session', 'destroy', { ubus_rpc_session: wsid });

sys.foreach('system', 'system', (x) => { sys.set('system', x['.name'], 'hostname', host); return false; });
sys.commit('system');

res = api('uploadCancel'); rc = res[0]; st = res[1];
check('uploadCancel drops the upload', rc == 0 && st?.upload == null && readfile('/tmp/orbo/system/upload') == null, [rc, st]);

r = upload('backup', 'not a backup', 40000);
check('an upload that is not gzip is refused as a backup', r[0] == 2, r);

/* ── factory reset ───────────────────────────────────────────────────── */

res = api('factoryReset', {}); rc = res[0]; st = res[1];
check('factory reset needs the confirmation word', rc == 2, [rc, st]);

unlink('/tmp/orbo-system-backup.tar.gz');

printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
