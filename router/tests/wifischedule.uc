#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/wifischedule.uc`, exit 0 = pass.
//
// Wi-Fi schedules (#360) against the real rpcd, uci and safe apply: a network is turned off during its off
// time and on again by "On until tomorrow", never while another change waits for Keep, and `release` leaves
// nothing off. The image has no radio, so only /etc/config/wireless is checked.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink, stat, mkdir } from 'fs';
import * as S from 'orbo.wifischedule';
import { local, parse_tz, DAYS } from 'orbo.parental';

const conn = ubus.connect(null, 60);
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function run(args) {
	const p = popen(`/usr/libexec/orbo-wifischedule ${args} 2>&1`, 'r');
	const out = p.read('all');

	return [p.close(), out];
}

const call = (object, method, args) => conn.call(object, method, args ?? {});
const off = (s) => cursor().get('wireless', s, 'disabled') == '1';
const status = () => call('orbo.wifischedule', 'status');

function wait(fn) {
	for (let i = 0; i < 60; i++) {
		if (fn())
			return true;

		sleep(1000);
	}

	return false;
}

const wireless = readfile('/etc/config/wireless'), orbo = readfile('/etc/config/orbo'), clock_file = stat(S.CLOCK_FILES[0]);

writefile('/etc/config/wireless', `
config wifi-device 'orbows0'
	option type 'mac80211'
	option band '2g'
	option path 'platform/orbo-no-such-device'

config wifi-iface 'lan_2g'
	option device 'orbows0'
	option mode 'ap'
	option network 'lan'
	option ssid 'Orbo Test'
	option encryption 'none'

config wifi-iface 'guest_2g'
	option device 'orbows0'
	option mode 'ap'
	option network 'guest'
	option ssid 'Orbo Test Guest'
	option encryption 'none'
`);

mkdir('/var/run/orbo', 0700);
writefile(S.CLOCK_FILES[0], '');
unlink(S.FILE);

const c = cursor();
const l = local(parse_tz(c.get('system', '@system[0]', 'timezone')), time());
const hhmm = (h) => sprintf('%02d:%02d', (l.hour + h + 24) % 24, l.min);

c.set('orbo', 'orbo_test_sched', S.TYPE);

for (let k, v in { iface: ['guest_2g'], day: DAYS, start: hhmm(-1), stop: hhmm(2) })
	c.set('orbo', 'orbo_test_sched', k, v);

/* ── another change waiting for Keep: nothing happens ────────────────── */

const sid = call('session', 'create', { timeout: 300 })?.ubus_rpc_session;

call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['wireless', 'read'], ['wireless', 'write']] });
call('orbo.apply', 'stage', { ubus_rpc_session: sid, label: 'test', ops: [{ op: 'set', config: 'wireless', section: 'lan_2g', values: { hidden: '1' } }] });
check('a change waits for Keep', call('orbo.apply', 'apply', { ubus_rpc_session: sid, timeout: 60 })?.state == 'confirming', conn.error());
c.commit('orbo');

let r = run('tick now');

check('nothing is turned off meanwhile', r[0] == 0 && !off('guest_2g') && !stat(S.FILE), r);
check('kept', wait(() => call('orbo.apply', 'keep', { ubus_rpc_session: sid }) != null), conn.error());

/* ── off, on until tomorrow, the schedule again ──────────────────────── */

r = run('tick now');
check('the network is off during its off time', wait(() => off('guest_2g')), [r, status()]);
check('the other one is not', !off('lan_2g'));

let n = null;

check('status', wait(() => { n = status()?.networks?.[0]; return n?.off && n.active && n.end > time() && n.ssid == 'Orbo Test Guest'; }), status() ?? conn.error());

n = call('orbo.wifischedule', 'override', { iface: 'guest_2g', on: true });
check('on until tomorrow', wait(() => !off('guest_2g')) && wait(() => status()?.networks?.[0]?.skipped > time()), [n ?? conn.error(), status()]);
n = call('orbo.wifischedule', 'override', { iface: 'guest_2g', on: false });
check('the schedule again', wait(() => off('guest_2g')), [n ?? conn.error(), status()]);
check('no apply left waiting', wait(() => call('orbo.apply', 'status', { ubus_rpc_session: sid })?.state == 'idle'));

r = run('release');
check('release turns it on again', r[0] == 0 && !off('guest_2g') && !stat(S.FILE), r);

/* ── clean up ────────────────────────────────────────────────────────── */

call('session', 'destroy', { ubus_rpc_session: sid });

if (wireless != null)
	writefile('/etc/config/wireless', wireless);
else
	unlink('/etc/config/wireless');

writefile('/etc/config/orbo', orbo);
unlink(S.FILE);
unlink(S.RUN);

if (!clock_file)
	unlink(S.CLOCK_FILES[0]);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
