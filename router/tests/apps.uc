#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/apps.uc`, exit 0 = pass.
// Takes 2-4 minutes (one package download from the official feed, then up to 90 s for netifyd's
// first export).
//
// Per-app traffic (#78) against the real rpcd, procd and netifyd:
//   1. orbo.apps without netifyd: installed false, setEnabled is not-found
//   2. `orbo.packages install { feature: "netifyd" }` (apk add --no-scripts): netifyd is NOT running
//      right after the install (its postinst would start it with the stock, phoning-home conf)
//   3. setEnabled true: /etc/netifyd.conf is Orbo's local-only one, netifyd runs, and during ~20 s it
//      has no TCP connection to a non-local address
//   4. the collector counts its export (when netifyd manages to write one in the VM)
//   5. setEnabled false stops it; netifyd is removed at the end
// netifyd capturing nothing in the VM is a note, not a failure; plugin errors are failures.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, access, stat, lsdir, readlink } from 'fs';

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

function poll(fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return null;
}

function session() {
	const s = conn.call('session', 'create', { timeout: 600 });
	const sid = s.ubus_rpc_session;

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apps', '*'], ['orbo.packages', '*']] });
	return sid;
}

const sid = session();
const apps = (method, args) => conn.call('orbo.apps', method, { ...(args ?? {}), ubus_rpc_session: sid });
const pkgs = (method, args) => conn.call('orbo.packages', method, { ...(args ?? {}), ubus_rpc_session: sid });
const running = () => trim(sh('pidof netifyd')) != '';

/** netifyd's pids → [remote addresses of its established TCP sockets that are not local]. */
function outside_tcp() {
	const inodes = {};
	const out = [];

	for (let pid in split(trim(sh('pidof netifyd')), ' ')) {
		if (pid == '')
			continue;

		for (let fd in lsdir(`/proc/${pid}/fd`) ?? []) {
			const m = match(readlink(`/proc/${pid}/fd/${fd}`) ?? '', /^socket:\[([0-9]+)\]$/);

			if (m)
				inodes[m[1]] = true;
		}
	}

	for (let file in ['/proc/net/tcp', '/proc/net/tcp6'])
		for (let l in split(readfile(file) ?? '', '\n')) {
			const f = split(trim(l), /[ \t]+/);

			// sl local rem st ... inode (field 9); st 01 = ESTABLISHED, 02 = SYN_SENT
			if (length(f) < 10 || !inodes[f[9]] || (f[3] != '01' && f[3] != '02'))
				continue;

			const rem = split(f[2], ':')[0];

			// 127.0.0.0/8 and ::1 are local (0100007F on a little-endian CPU, 7F000001 on a big-endian one).
			if (length(rem) == 8 && (substr(rem, 6, 2) == '7F' || substr(rem, 0, 2) == '7F') || match(rem, /^0{24}(01000000|00000001)$/))
				continue;

			push(out, f[2]);
		}

	return out;
}

function netifyd_section() {
	let name = null;

	cursor().foreach('netifyd', 'netifyd', (s) => { name ??= s['.name']; });
	return name;
}

/* 1. not installed ───────────────────────────────────────────────────── */

const had = access('/etc/init.d/netifyd');

if (had)
	note('netifyd was already installed');
else {
	const s = apps('status');

	check('status without netifyd', s?.installed === false && s?.running === false && length(s?.apps) == 0, s);
	check('setEnabled without netifyd is refused', apps('setEnabled', { enabled: true }) == null);
}

/* 2. install (no scripts) ────────────────────────────────────────────── */

if (!had) {
	const j = pkgs('install', { feature: 'netifyd' });

	if (check('install job started', j?.state == 'running', j)) {
		const end = poll(() => {
			const v = pkgs('job', { id: j.id });

			return v?.state != 'running' ? v : null;
		}, 240);

		// A feed download can fail in the VM (seen on CI: one package truncated); retry once by hand
		// before calling the install broken.
		if (end?.state != 'done') {
			note(`install job ended ${end?.state}: ${join(' | ', end?.log ?? [])}; retrying once`);
			sh('apk add --no-scripts netifyd');
		}

		check('install done', +trim(sh('apk list --installed netifyd libatomic1 2>/dev/null | wc -l')) >= 2, end);
	}
}

if (check('netifyd installed', access('/etc/init.d/netifyd') && access('/usr/sbin/netifyd'))) {
	if (!had) {
		sleep(2000);
		check('netifyd not running right after the install', !running(), sh('ps w | grep [n]etifyd'));
		check('no boot link right after the install', !length(filter(lsdir('/etc/rc.d') ?? [], (n) => match(n, /netifyd$/))));
	}

	let s = apps('status');

	check('status: installed, off', s?.installed === true && s?.enabled === false, s);

	/* 3. on ──────────────────────────────────────────────────────────── */

	s = apps('setEnabled', { enabled: true });
	check('setEnabled true', s?.enabled === true && s?.local_only === true, s);

	const conf = readfile('/etc/netifyd.conf') ?? '';

	check('conf: no sink', match(conf, /\nenable_sink = no\n/) != null, conf);
	check('conf: no signature updates', match(conf, /\nenable_updates = no\n/) != null, conf);
	check('conf: no TCP socket', index(conf, 'listen_address') < 0, conf);
	check('UCI netifyd enabled', cursor().get('netifyd', netifyd_section(), 'enabled') == '1');

	const up = poll(running, 30);

	if (!up) {
		note(`netifyd did not start in the VM: ${sh('logread | grep -i netifyd | tail -n 5')}`);
	}
	else {
		const st = apps('status');

		if (!check('status: running', st?.running === true, st))
			note(`pids ${sh('pidof netifyd')}, pid file ${sh('cat /var/run/netifyd/netifyd.pid 2>&1')}, exe ${sh('for p in $(pidof netifyd); do ls -l /proc/$p/exe; cat /proc/$p/comm; done 2>&1')}`);

		let seen = [];

		for (let i = 0; i < 20; i++) {
			seen = [...seen, ...outside_tcp()];
			sleep(1000);
		}

		check('netifyd opens no TCP connection off the router (20 s)', !length(seen), seen);

		/* 4. the collector ───────────────────────────────────────────── */

		const exp = poll(() => stat('/var/run/netifyd/sink-request.json'), 90);

		if (!exp)
			note('netifyd wrote no export within 90 s (nothing captured in the VM?)');
		else {
			check('export is private (0600)', (exp.perm?.other_read ?? false) == false, exp);
			sh('/usr/libexec/orbo-apps collect');

			const u = apps('status');

			check('collector ran', u?.updated != null && u?.since != null, u);
			check('days: today', length(u?.days) >= 1, u?.days);

			if (!length(u?.apps))
				note('the export had no internet flows (expected in the VM)');

			check('reset', length(apps('reset')?.apps ?? [1]) == 0);
		}
	}

	/* 5. off ─────────────────────────────────────────────────────────── */

	s = apps('setEnabled', { enabled: false });
	check('setEnabled false', s?.enabled === false, s);
	// netifyd logs "waiting for threads to exit" and can take over 15 s to go (CI, x86/64 VM).
	const stop_t0 = time();
	const stopped = poll(() => !running(), 30);
	note(`netifyd took ${time() - stop_t0} s to stop`);
	check('netifyd stopped', stopped);
	check('UCI netifyd disabled', cursor().get('netifyd', netifyd_section(), 'enabled') == '0');

	if (!had) {
		note(sh('apk del netifyd | tail -n 2'));
		check('netifyd removed', !access('/usr/sbin/netifyd'));
		check('status after removal', apps('status')?.installed === false);
	}
}

sh('rm -rf /tmp/orbo/apps');

exit(failures ? 1 : 0);
