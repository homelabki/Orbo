#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/guestpass.uc`, exit 0 = pass.
//
// Guest access that ends by itself (#359) against the real rpcd: start through safe apply, the time left, the
// end by the job of busybox crond, `end` now, the wait for a change that waits for Keep, and ntpd's hook. The
// image has no radio: the Wi-Fi itself needs a real router (#69).

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink, stat } from 'fs';
import * as G from 'orbo.guestpass';

const conn = ubus.connect(null, 60);
const OLD = 'sunny-guest-2026';
const FLAG = G.CLOCK[0];
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function run(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r'), out = p.read('all');
	p.close();
	return out;
}

const call = (object, method, args) => conn.call(object, method, args ?? {});
const guest = (o) => cursor().get('wireless', 'guest_2g', o);
const pass = () => call('orbo.guestpass', 'status')?.pass;

function wait_for(fn, s) {
	for (let i = 0; i < s; i++) {
		if (fn())
			return true;

		sleep(1000);
	}

	return false;
}

/* ── one radio without hardware, put back at the end ─────────────────── */

const wireless = readfile('/etc/config/wireless'), orbo = readfile('/etc/config/orbo'), flag = stat(FLAG) != null;

writefile('/etc/config/wireless', `
config wifi-device 'orbogp0'
	option type 'mac80211'
	option band '2g'
	option path 'platform/orbo-no-such-device'

config wifi-iface 'guest_2g'
	option device 'orbogp0'
	option mode 'ap'
	option network 'guest'
	option ssid 'Orbo Guest Test'
	option encryption 'sae-mixed'
	option key '${OLD}'
	option disabled '1'
`);

const sid = call('session', 'create', { timeout: 900 }).ubus_rpc_session;

call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['wireless', 'read'], ['wireless', 'write'], ['orbo', 'read'], ['orbo', 'write']] });

function start(args) {
	const r = call('orbo.guestpass', 'start', { ubus_rpc_session: sid, ...args });

	if (!check('start is staged', r != null, conn.error()))
		return;

	check('applied', call('orbo.apply', 'apply', { ubus_rpc_session: sid, timeout: 60 }) != null, conn.error());
	sleep(2000);
}

const keep = () => check('kept', call('orbo.apply', 'keep', { ubus_rpc_session: sid }) != null, conn.error());

/* ── ntpd's hook ─────────────────────────────────────────────────────── */

const hook = (stratum) => call('hotplug.ntp', 'call', { env: ['ACTION=stratum', `stratum=${stratum}`] });

unlink(FLAG);
hook(16);
sleep(2000);
check('ntpd without a server: the clock is not trusted', stat(FLAG) == null);
hook(3);
check('ntpd reached a server: it is', wait_for(() => stat(FLAG) != null, 10), run('ls -la /var/run/orbo /etc/hotplug.d/ntp'));

/* ── a pass that is over ─────────────────────────────────────────────── */

const st = call('orbo.guestpass', 'status');

check('a guest access can be made', st?.ready === true && st?.clock === true && st?.pass == null, st);
start({ hours: 2, end: 'off' });

const key = guest('key');

check('the guest Wi-Fi is on with a new password', guest('disabled') == null && key != OLD && match(key, /^[a-z2-9-]{14}$/), guest('disabled'));

let p = pass();

check('the time left', p?.state == 'active' && p.left > 7100 && p.left <= 7200, p);

// Over, while its start still waits for Keep.
const c = cursor();

unlink(G.END);
writefile(G.END, c.get('orbo', G.SECTION, 'id'));
run('/usr/libexec/orbo-guestpass tick now');
check('nothing is done while a change waits for Keep', guest('key') == key && pass()?.state == 'ending' && pass()?.wait == 'busy', pass());
keep();
run('/usr/libexec/orbo-guestpass tick now');
// (cron may hold the lock: its own run then ends the pass.)
check('ended: off, with another password', wait_for(() => guest('disabled') == '1' && pass() == null, 90) && guest('key') != key, [guest('disabled'), pass()]);
check('the mark for schedules', cursor().get('orbo', G.SECTION, 'off') == '1');
check('nothing left behind', stat(G.STATE) == null && stat(G.END) == null, [stat(G.STATE), stat(G.END)]);

/* ── end now ─────────────────────────────────────────────────────────── */

start({ hours: 1, end: 'password' });
keep();

const key2 = guest('key');

p = call('orbo.guestpass', 'end');
check('end answers at once', p?.pass?.state == 'ending', p ?? conn.error());
check('ended: another password, still on', wait_for(() => pass() == null, 90) && guest('key') != key2 && guest('disabled') == null, pass());

const logs = run('logread') + (readfile('/tmp/orbo/events/log') ?? '') + (readfile('/var/run/orbo/apply.json') ?? '');

for (let k in [key, key2, guest('key')])
	check('no password in the logs and events', index(logs, k) < 0);

/* ── clean up ────────────────────────────────────────────────────────── */

call('session', 'destroy', { ubus_rpc_session: sid });

if (wireless != null)
	writefile('/etc/config/wireless', wireless);
else
	unlink('/etc/config/wireless');

writefile('/etc/config/orbo', orbo);

if (!flag)
	unlink(FLAG);

for (let f in [G.STATE, G.END, G.RUN])
	unlink(f);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
