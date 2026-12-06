#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/tailscale.uc`, exit 0 = pass.
// Takes 1–2 minutes (one large package download from the official feed).
//
// Tailscale (#209) against the real rpcd, procd, fw4 and tailscaled:
//   1. orbo.tailscale without the package: installed false, writes are not-found; the firewall zone
//      (orbo_ts on interface orbo_ts, device tailscale0) staged → apply → keep: fw4 has the `tailscale` zone chains; removed again
//   2. `apk add tailscale` (what the install card does) when it fits: status installed, running and
//      signed out; setOptions runs `tailscale set` (accept routes on/off, read back from its prefs);
//      login starts in the background (the login URL itself needs Tailscale's servers: only noted);
//      logout; off / on through the init script
// It removes tailscale again at the end. No tailnet account is used.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, access } from 'fs';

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

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

function session() {
	const s = conn.call('session', 'create', { timeout: 300 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['firewall', 'network'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.tailscale', '*']] });
	return sid;
}

const sid = session();
const apply = (method, args) => conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
const ts = (method, args) => conn.call('orbo.tailscale', method, { ...(args ?? {}), ubus_rpc_session: sid });

function apply_keep(what) {
	let s = apply('apply', { timeout: 60 });
	check(`${what}: confirming`, s?.state == 'confirming', s);
	s = apply('keep');
	return check(`${what}: kept`, s?.state == 'idle' && s?.last?.outcome == 'kept', s);
}

/* 1. without the package; the firewall zone ───────────────────────────── */

const had = access('/usr/sbin/tailscale');

if (had)
	note('tailscale was already installed');
else {
	const s = ts('status');
	check('status without tailscale', s?.installed === false && s?.running === false && s?.firewall == 'none', s);
	check('lan subnets', length(s?.lan_subnets) >= 1, s?.lan_subnets);
	check('setEnabled without tailscale is refused', ts('setEnabled', { enabled: true }) == null);
}

let st = ts('setFirewall', { enabled: true });
check('firewall zone staged', st?.state == 'staged', st);
check('status sees the staged zone', ts('status')?.firewall == 'orbo');
check('not committed yet', cursor().get('firewall', 'orbo_ts') == null);
apply_keep('Tailscale zone');
check('zone committed', cursor().get('firewall', 'orbo_ts', 'name') == 'tailscale');
wait_until('fw4 has the tailscale zone', () => index(sh('nft list chain inet fw4 forward_tailscale'), 'forward_tailscale') >= 0, 20);
// fw4 renders forwardings into the zone once tailscale0 exists (netifd brings orbo_ts up, the
// iface hotplug reloads fw4): checked below, after tailscaled has started.
const forwarded = () => {
	const rules = sh('nft list ruleset');

	return index(rules, 'lan to tailscale') >= 0 || index(rules, 'accept_to_tailscale') >= 0;
};

check('interface orbo_ts on tailscale0', cursor().get('network', 'orbo_ts', 'device') == 'tailscale0');

/* 2. with the package ─────────────────────────────────────────────────── */

const free_kb = +(match(sh('df -k /overlay 2>/dev/null || df -k /'), /\n[^\n]*[ \t]([0-9]+)[ \t]+[0-9]+%/)?.[1] ?? 0);

if (!had && free_kb < 60 * 1024)
	note(`only ${free_kb} KiB free: tailscale not installed`);
else {
	if (!had)
		note(sh('apk add tailscale | tail -n 3'));

	if (check('tailscale installed', access('/usr/sbin/tailscale'))) {
		ts('setEnabled', { enabled: true });

		const s = wait_until('tailscaled answers', () => { const x = ts('status'); return x?.running ? x : null; }, 30);

		if (s) {
			check('status: installed, on at boot', s.installed === true && s.enabled === true, s);
			check('status: a known state', index(['needs-login', 'starting', 'running', 'stopped', 'needs-approval'], s.state) >= 0, s.state);
			check('status: options read from the prefs', type(s.options) == 'object', s.options);
			check('status read over the LocalAPI socket', s.source == 'localapi', s.source);
			if (!wait_until('lan → tailscale forwarding in fw4 once tailscale0 is up', forwarded, 30))
				note(sh("ip link show tailscale0; ifstatus orbo_ts | head -n 5; nft list chain inet fw4 forward_lan"));

			let o = ts('setOptions', { accept_routes: true });
			check('setOptions: accept routes on', o?.options?.accept_routes === true, o);
			o = ts('setOptions', { accept_routes: false });
			check('setOptions: accept routes off', o?.options?.accept_routes === false, o);
			check('setOptions needs an option', ts('setOptions', {}) == null);

			if (s.state == 'needs-login') {
				// Waits on the state (#335): the job is detached, the reply may come before it runs.
				const started = (x) => x?.pending == 'login' || x?.auth_url != null;
				const l = ts('login');
				let seen = started(l) ? l : null;

				for (let i = 0; i < 10 && !seen; i++) {
					sleep(500);
					const x = ts('status');
					seen = started(x) ? x : null;
				}

				check('login started in the background', seen != null, l);

				// The URL itself comes from Tailscale's servers: only noted when the VM cannot reach them.
				let url = null;

				for (let i = 0; i < 20 && url == null; i++) {
					url = ts('status')?.auth_url;

					if (url == null)
						sleep(1000);
				}

				if (url)
					check('login URL is https', match(url, /^https:\/\//), url);
				else
					note('no login URL within 20 s: Tailscale servers unreachable from the VM?');

				const lo = ts('logout');
				check('logout started', lo?.pending == 'logout' || lo?.state == 'needs-login', lo);
			}
		}
		else
			note(sh('logread | grep -i tailscale | tail -n 10'));

		let off = ts('setEnabled', { enabled: false });
		check('off: stopped, not at boot', off?.running === false && off?.enabled === false, off);
		check('options null while off', off?.options == null);
	}
}

/* cleanup ─────────────────────────────────────────────────────────────── */

st = ts('setFirewall', { enabled: false });
check('zone removal staged', st?.state == 'staged', st);
apply_keep('Tailscale zone removed');
check('zone gone', cursor().get('firewall', 'orbo_ts') == null && cursor().get('firewall', 'orbo_ts_wan') == null && cursor().get('network', 'orbo_ts') == null);

if (!had && access('/usr/sbin/tailscale')) {
	note(sh('apk del tailscale | tail -n 2'));
	sh('rm -rf /etc/tailscale /etc/config/tailscale /etc/config/tailscale.apk-new /var/run/orbo/tailscale');
	check('status after removal', ts('status')?.installed === false);
}

conn.call('session', 'destroy', { ubus_rpc_session: sid });
printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
