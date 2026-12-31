#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/homeassistant.uc`, exit 0 = pass.
//
// Home Assistant (#258) against the real rpcd, procd, safe apply and a local mosquitto broker:
//   1. orbo.homeassistant without the MQTT client: defaults, a refused configure, test = not-installed
//   2. the feature `mqtt` through orbo.packages install (what the install card does), and a broker
//      (mosquitto-ssl, for mosquitto_passwd) on 127.0.0.1: 18830 anonymous, 18831 with a password
//   3. test: ok, refused, wrong password, right password (with a space: the options file)
//   4. configure + publish: the retained discovery document, availability and state; the password
//      is in the 0600 secret file only, never in UCI
//   5. commands: the procd listener runs; a pause command from "Home Assistant" goes through safe
//      apply (own session) and is kept; resume removes it again; Wi-Fi is not in the VM
//   6. forget: the retained messages are cleared, the listener stops
//   7. mqtt_tls replaces the plain client (apk `!mosquitto-client-nossl`)
// Everything is removed again at the end. Skipped (noted) when the feed cannot be reached.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, access, readfile, writefile, mkdir } from 'fs';

const conn = ubus.connect(null, 60);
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

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

const ha = (method, args) => conn.call('orbo.homeassistant', method, args ?? {});
const DIR = '/tmp/orbo-ha-test';

function cleanup() {
	sh(`[ -f ${DIR}/pid ] && kill $(cat ${DIR}/pid)`);
	sh(`rm -rf ${DIR}`);
	ha('configure', { enabled: false, commands: false });
	sh('uci -q delete orbo.homeassistant; uci commit orbo');
	sh('rm -f /etc/orbo/homeassistant.secret /etc/orbo/homeassistant-ca.pem');
	sh('/etc/init.d/orbo-homeassistant restart');
	sh('uci -q delete orbo_parental.dev_020000000058; uci commit orbo_parental');
	sh('apk del mosquitto-ssl mosquitto-client-ssl mosquitto-client-nossl >/dev/null');
	sh("sed -i '/^!mosquitto-client-nossl$/d; /^!libmosquitto-nossl$/d' /etc/apk/world");
}

function job_done(job) {
	return wait_until(`package job ${job?.id}`, () => {
		const j = conn.call('orbo.packages', 'job', { id: job?.id });
		return j?.state == 'done' || j?.state == 'failed' ? j : null;
	}, 180);
}

/** One retained message (or null) from the anonymous listener. */
function retained(topic) {
	const out = trim(sh(`mosquitto_sub -h 127.0.0.1 -p 18830 -t '${topic}' -C 1 -W 3`));

	return out == '' || index(out, 'Timed out') >= 0 ? null : out;
}

/* 1. without the client ───────────────────────────────────────────────── */

check('plugin answers', ha('status') != null, conn.error());

if (access('/usr/bin/mosquitto_pub'))
	note('a mosquitto client was already installed');
else {
	const s = ha('status');
	check('defaults', s?.settings?.enabled === false && s?.settings?.port == 1883 && s?.client === null && s?.password_set === false, s);
	check('test without a client', ha('test', { host: '127.0.0.1' })?.error == 'not-installed');
}

check('enabled without a broker is refused', ha('configure', { enabled: true }) == null);
check('nothing saved', cursor().get('orbo', 'homeassistant') == null);
check('cron line', index(readfile('/etc/crontabs/root') ?? '', '/usr/libexec/orbo-homeassistant tick') >= 0);
check('init script', access('/etc/init.d/orbo-homeassistant', 'x'));

/* 2. client and broker ────────────────────────────────────────────────── */

const job = conn.call('orbo.packages', 'install', { feature: 'mqtt' });
const j = job ? job_done(job) : null;

if (!job || j?.state != 'done' || !access('/usr/bin/mosquitto_pub')) {
	note(`the MQTT client could not be installed (feed unreachable?): ${conn.error() ?? j?.error}`);
	cleanup();
	exit(failures ? 1 : 0);
}

check('mqtt installed', filter(conn.call('orbo.packages', 'features')?.features ?? [], (f) => f.id == 'mqtt')[0]?.installed === true);
let st = ha('status');

check('status: client nossl', st?.client == 'nossl', [st, conn.error()]);
note(sh('apk add mosquitto-ssl | tail -n 2'));

if (!access('/usr/sbin/mosquitto') || !access('/usr/bin/mosquitto_passwd')) {
	note('no mosquitto broker with mosquitto_passwd in the feed: broker checks skipped');
	cleanup();
	exit(failures ? 1 : 0);
}

mkdir(DIR, 0755);
sh(`mosquitto_passwd -b -c ${DIR}/passwd orbo 'p w-7319'`);
writefile(`${DIR}/mosquitto.conf`, `user root
per_listener_settings true
pid_file ${DIR}/pid
listener 18830 127.0.0.1
allow_anonymous true
listener 18831 127.0.0.1
allow_anonymous false
password_file ${DIR}/passwd
`);
sh(`mosquitto -d -c ${DIR}/mosquitto.conf`);
wait_until('broker listens', () => index(sh('netstat -ltn'), ':18831') >= 0, 10);

/* 3. test ─────────────────────────────────────────────────────────────── */

let t = ha('test', { host: '127.0.0.1', port: 18830 });
check('test: anonymous ok', t?.ok === true, t);
t = ha('test', { host: '127.0.0.1', port: 18839 });
check('test: refused', t?.ok === false && t?.error == 'refused', t);
t = ha('test', { host: '127.0.0.1', port: 18831, username: 'orbo', password: 'nope' });
check('test: wrong password', t?.ok === false && t?.error == 'auth', t);
t = ha('test', { host: '127.0.0.1', port: 18831, username: 'orbo', password: 'p w-7319' });
check('test: password with a space through the options file', t?.ok === true, t);
check('test saved nothing', cursor().get('orbo', 'homeassistant') == null);

/* 4. configure and publish ────────────────────────────────────────────── */

let s = ha('configure', { enabled: true, host: '127.0.0.1', port: 18831, username: 'orbo', password: 'p w-7319', trackers: 'all' });
check('configure', s?.settings?.enabled === true && s?.password_set === true && match(s?.settings?.node_id ?? '', /^orbo_[0-9a-f]{12}$/), s);
check('no password in the reply', index(sprintf('%J', s), 'p w-7319') < 0);
check('no password in UCI', index(sh('uci show orbo'), 'p w-7319') < 0);
check('secret file 0600', match(sh('ls -l /etc/orbo/homeassistant.secret'), /^-rw-------/) != null, sh('ls -l /etc/orbo/homeassistant.secret'));

const node = s?.settings?.node_id;

sh('/usr/libexec/orbo-homeassistant publish --discovery');

let doc = null;

try {
	doc = json(retained(`homeassistant/device/${node}/config`) ?? 'null');
}
catch (e) {
	doc = null;
}

check('discovery retained', doc?.dev?.ids?.[0] == node && doc?.cmps?.internet?.p == 'binary_sensor' && doc?.state_topic == `orbo/${node}/state`, doc);
check('no command entities yet', doc?.cmps?.reboot == null);
check('availability online', retained(`orbo/${node}/status`) == 'online');

let state = null;

try {
	state = json(retained(`orbo/${node}/state`) ?? 'null');
}
catch (e) {
	state = null;
}

check('state retained', state?.internet in ['ON', 'OFF'] && type(state?.home) == 'object' && state?.clients != null, state);
check('last publish ok', ha('status')?.last?.ok === true, ha('status')?.last);
check('options file 0600', match(sh('ls -l /var/run/orbo/homeassistant/mosquitto_pub'), /^-rw-------/) != null);

/* 5. commands ─────────────────────────────────────────────────────────── */

s = ha('configure', { commands: true });
check('commands on', s?.settings?.commands === true, s);
wait_until('listener runs', () => ha('status')?.listening, 20);
sleep(2000);

const kept = () => {
	const a = conn.call('orbo.apply', 'status', {});
	return a?.state == 'idle' && a?.last?.outcome == 'kept';
};

sh(`mosquitto_pub -h 127.0.0.1 -p 18830 -t 'orbo/${node}/cmd/pause/020000000058' -m ON`);
wait_until('pause from Home Assistant applied and kept', () => cursor().get('orbo_parental', 'dev_020000000058') != null && kept(), 60);
check('paused', cursor().get('orbo_parental', 'dev_020000000058', 'paused') == '1');
check('the event log names Home Assistant', index(sprintf('%J', conn.call('orbo.events', 'list', {})), 'Home Assistant') >= 0);
wait_until('state shows the pause', () => index(retained(`orbo/${node}/state`) ?? '', '"020000000058"') >= 0, 20);

try {
	doc = json(retained(`homeassistant/device/${node}/config`) ?? 'null');
}
catch (e) {
	doc = null;
}

check('restart button and pause switches announced', doc?.cmps?.reboot?.p == 'button', doc?.cmps ? keys(doc.cmps) : doc);

sh(`mosquitto_pub -h 127.0.0.1 -p 18830 -t 'orbo/${node}/cmd/pause/020000000058' -m OFF`);
wait_until('resume applied and kept', () => cursor().get('orbo_parental', 'dev_020000000058') == null && kept(), 60);

/* 6. forget ───────────────────────────────────────────────────────────── */

s = ha('configure', { enabled: false, forget: true });
check('off', s?.settings?.enabled === false && s?.listening === false, s);
wait_until('discovery cleared', () => retained(`homeassistant/device/${node}/config`) == null, 15);
check('state cleared', retained(`orbo/${node}/state`) == null);
check('no listener instance', index(sh('ubus call service list \'{"name":"orbo-homeassistant"}\''), 'listener') < 0);

/* 7. TLS client replaces the plain one ───────────────────────────────── */

const tj = conn.call('orbo.packages', 'install', { feature: 'mqtt_tls' });
const tjd = tj ? job_done(tj) : null;

if (!tj)
	note(`mqtt_tls not installed: ${conn.error()}`);
else {
	check('mqtt_tls job done', tjd?.state == 'done', tjd);
	check('client is ssl', ha('status')?.client == 'ssl', ha('status'));
	check('plain client gone', index(sh('apk info -e mosquitto-client-nossl'), 'mosquitto-client-nossl') < 0);
}

cleanup();
exit(failures ? 1 : 0);
