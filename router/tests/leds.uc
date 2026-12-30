#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/leds.uc`, exit 0 = pass.
//
// The device's lights (#400) with the real rpcd, uci, init script and cron line. The image has no LED, so the
// job works on plain files in /tmp: the kernel's side of it is in router/tests/unit/leds.test.uc only.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink, stat, mkdir } from 'fs';
import * as L from 'orbo.leds';

const conn = ubus.connect(null, 60);
const DIR = '/tmp/orbo-leds-test', LED = `${DIR}/green:lan-1`, CALLED = '/tmp/orbo-leds-test-init';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r');
	const out = p.read('all');

	return [p.close(), out];
}

const job = (cmd) => sh(`ORBO_LEDS_SYSFS=${DIR} ORBO_LEDS_INIT=${DIR}.sh /usr/libexec/orbo-leds ${cmd}`);
const val = (a) => trim(readfile(`${LED}/${a}`) ?? '');
const call = (method, args) => conn.call('orbo.leds', method, args ?? {});

const orbo = readfile('/etc/config/orbo'), sys = readfile('/etc/config/system');

/* ── the plugin, on a device without a LED ───────────────────────────── */

const st = call('status');

check('status', st?.mode == 'on' && type(st.count) == 'int' && st.blink == 0 && !st.dark, st ?? conn.error());

if (st?.count == 0) {
	check('no LED: blink is refused', call('blink') == null && conn.error(true) == 4);
	check('no LED: off is refused', call('set', { mode: 'off' }) == null && conn.error(true) == 4);
}

check('bad hours are refused', call('set', { mode: 'schedule', start: '22:00', stop: '22:00' }) == null && conn.error(true) == 2);
check('on is accepted', call('set', { mode: 'on' })?.mode == 'on', conn.error());
check('on needs no cron work', !stat(L.STATE));
check('enabled at boot', sh('ls /etc/rc.d/S99orbo-leds')[0] == 0);
check('cron line', index(readfile('/etc/crontabs/root') ?? '', '[ ! -e /var/run/orbo/leds.json ] || /usr/libexec/orbo-leds tick') >= 0);

/* ── the job, on plain files (without cron, which would look at the real /sys) ── */

sh('/etc/init.d/cron stop');
sh(`rm -rf ${DIR} ${CALLED}`);
mkdir(DIR);
mkdir(LED);
writefile(`${DIR}.sh`, `#!/bin/sh\necho "$1" >> ${CALLED}\n`);
sh(`chmod 755 ${DIR}.sh`);

for (let a, v in { max_brightness: '255', brightness: '40', trigger: '[none] timer netdev', multi_intensity: '10 0 200' })
	writefile(`${LED}/${a}`, `${v}\n`);

function mode(m) {
	const c = cursor();

	c.set('orbo', 'leds', 'leds');
	c.set('orbo', 'leds', 'mode', m);
	c.commit('orbo');
}

mode('off');

let r = job('tick');

check('off', r[0] == 0 && val('brightness') == '0' && json(readfile(L.STATE) ?? 'null')?.saved?.['green:lan-1']?.brightness == 40, [r, readfile(L.STATE)]);
check('status says so', call('status')?.dark === true, call('status'));

system(`ORBO_LEDS_SYSFS=${DIR} ORBO_LEDS_INIT=${DIR}.sh /usr/libexec/orbo-leds blink >/dev/null 2>&1 &`);

for (let i = 0; i < 50 && val('trigger') != 'timer'; i++)
	sleep(200);

const left = call('status')?.blink;

check('blinks', val('trigger') == 'timer' && val('brightness') == '255' && left > 0 && left <= 60, [val('trigger'), left]);
// Plain files keep the last word written: no [brackets], so "timer" reads as no trigger here.
r = job('stop');
check('stopped: off again', r[0] == 0 && val('brightness') == '0' && call('status')?.blink === 0, [r, call('status')]);

mode('on');
r = job('tick');
check('on again as before', r[0] == 0 && val('brightness') == '40' && val('multi_intensity') == '10 0 200' && !stat(L.STATE), [r, val('brightness')]);
check('then OpenWrt\'s own LED setup', trim(readfile(CALLED) ?? '') == 'start', readfile(CALLED));
check('/etc/config/system is as it was', readfile('/etc/config/system') == sys);
check('unlocked', !stat(L.LOCK));

/* ── clean up ────────────────────────────────────────────────────────── */

sh(`pkill -f 'orbo-leds blink'; rm -rf ${DIR} ${DIR}.sh ${CALLED}`);
unlink(L.STATE);
writefile('/etc/config/orbo', orbo);
sh('/etc/init.d/cron start');

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
