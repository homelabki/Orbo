#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/wizard.uc`, exit 0 = pass.
// Takes about 2 minutes (three safe applies).
//
// Exercises orbo.wizard end to end against the real rpcd, netifd and procd:
//   1. status, timezones, defaults; validate reports errors without staging anything
//   2. a full plan: stage (one "Setup wizard" change set replacing earlier changes) → finish refused
//      → apply → health checks → keep → UCI holds the plan → finish writes the root password
//   3. revert path: stage another plan, apply, revert → the config is back as it was, finish refused
//   4. restore: a `sysupgrade -b` backup taken at the start is staged as one change set, applied and
//      kept: the VM is back to its original configuration
//   5. mesh node (#117): with a fake /var/run/orbo/mesh-join.json and a pretend 5 GHz radio, a node
//      plan stages the main router's roaming settings (usteer, 802.11r/k/v) and the backhaul channel;
//      checked in `orbo.apply diff`, then discarded (applying would turn the LAN into a DHCP client)
// The plan keeps the LAN address and the CI SSH key, so the test never cuts its own connection.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { readfile, writefile, popen, unlink, access, mkdir } from 'fs';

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

function session() {
	const s = conn.call('session', 'create', { timeout: 600 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'usteer', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.wizard', '*']] });
	return sid;
}

/**
 * orbo.wizard through uhttpd's /ubus on 8888, as the browser calls it: { rc, data }, with the
 * plugin's error body next to a non-zero status ({ error: { kind, message, fields } }).
 */
function wizard(sid, method, args) {
	const body = sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, 'orbo.wizard', method, args ?? {}] });

	writefile('/tmp/orbo-wizard-req.json', body);

	const out = sh("uclient-fetch -q -T 60 -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-wizard-req.json http://127.0.0.1:8888/ubus 2>/dev/null");

	unlink('/tmp/orbo-wizard-req.json');

	let res = null;

	try { res = json(out); } catch (e) { res = null; }

	return { rc: res?.result?.[0] ?? -1, data: res?.result?.[1] ?? res?.error ?? out };
}

function apply(sid, method, args) {
	return conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
}

function committed(config, section, option) {
	return cursor().get(config, section, option);
}

function first_section(config, type_) {
	let name = null;

	cursor().foreach(config, type_, (s) => { name ??= s['.name']; });
	return name;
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

/** apply → wait until no check is pending → the status. */
function apply_and_settle(sid) {
	const s = apply(sid, 'apply', { timeout: 90 });

	check('confirming', s?.state == 'confirming', s);

	return wait_until('checks settle', () => {
		const st = apply(sid, 'status');

		if (st?.state != 'confirming')
			return st;

		return length(filter(st?.checks ?? [], (c) => c.status == 'pending')) == 0 ? st : null;
	}, 60);
}

const sys = first_section('system', 'system');
const original = {
	hostname: committed('system', sys, 'hostname'),
	zonename: committed('system', sys, 'zonename'),
	lan_leasetime: committed('dhcp', 'lan', 'leasetime'),
	lan_ipaddr: committed('network', 'lan', 'ipaddr'),
	shadow: readfile('/etc/shadow'),
	keys: readfile('/etc/dropbear/authorized_keys'),
	configured: committed('orbo', 'main', 'configured'),
};

// The backup for part 4, taken before anything changes.
const BACKUP = '/tmp/orbo-wizard-backup.tar.gz';

sh(`sysupgrade -b ${BACKUP} >/dev/null 2>&1`);
check('sysupgrade -b made a backup', length(readfile(BACKUP) ?? '') > 100);

const A = session();

/* 1. reads and validate ──────────────────────────────────────────────── */

let st = wizard(A, 'status').data;

check('status has the wizard fields', type(st?.configured) == 'bool' && st?.password_set == true && st?.steps?.[0] == 'welcome' && type(st?.radios) == 'array', st);
check('no Wi-Fi step without radios', !('wifi' in (st?.steps ?? [])) || length(st.radios) > 0, st);

const zones = wizard(A, 'timezones').data?.zones ?? [];

check('timezones include Europe/Paris and UTC',
	length(filter(zones, (z) => z.name == 'Europe/Paris' && z.tz == 'CET-1CEST,M3.5.0,M10.5.0/3')) == 1 &&
	length(filter(zones, (z) => z.name == 'UTC')) == 1, length(zones));

const plan = wizard(A, 'defaults').data?.plan;

check('defaults: a router plan', plan?.mesh?.mode == 'router' && type(plan?.ports?.roles) == 'object' && plan?.lan?.address == '192.168.1.1', plan);
check('defaults: no password, the CI key', plan?.admin?.password == null && length(plan?.admin?.ssh?.keys ?? []) >= 1, plan?.admin);
check('defaults: one WAN port', length(filter(values(plan?.ports?.roles ?? {}), (r) => r == 'wan')) == 1, plan?.ports);

let v = wizard(A, 'validate', { plan }).data;

check('defaults validate', v?.valid == true, v?.errors);

const bad = json(sprintf('%J', plan));

bad.system.hostname = 'not a hostname';
bad.lan.dhcp.leasetime = 0;
v = wizard(A, 'validate', { plan: bad }).data;
check('validate maps errors to steps',
	v?.valid == false &&
	length(filter(v.errors, (e) => e.field == 'system.hostname' && e.step == 'system')) == 1 &&
	length(filter(v.errors, (e) => e.field == 'lan.dhcp.leasetime' && e.step == 'lan')) == 1, v);

let r = wizard(A, 'stage', { plan: bad });

check('stage refuses an invalid plan', r.rc == 2 && r.data?.error?.kind == 'invalid' && r.data?.error?.fields?.['system.hostname'] == 'bad-value', r);
check('nothing staged after a refusal', apply(A, 'status')?.changes == 0);

/* 2. full plan → apply → keep → finish ───────────────────────────────── */

const PASSWORD = 'orbo-wizard-ci-' + substr(sprintf('%x', time()), -6);
const full = json(sprintf('%J', plan));

full.admin.password = PASSWORD;
full.system.hostname = 'orbo-ci';
full.system.zonename = 'Europe/Paris';
full.system.update_check = false;
full.system.theme = 'dark';
full.lan.dhcp.leasetime = 6;
full.internet.uplinks[0].name = 'QEMU uplink';

// An earlier change in this session: the wizard drops it.
apply(A, 'stage', { ops: [{ op: 'set', config: 'system', section: sys, values: { description: 'dropped' } }], label: 'Earlier' });

v = wizard(A, 'validate', { plan: full }).data;
check('full plan validates with changes', v?.valid == true && length(v?.changes ?? []) > 0, v);

r = wizard(A, 'stage', { plan: full });
check('stage: staged', r.rc == 0 && r.data?.state == 'staged', r);

const diff = apply(A, 'diff')?.changes ?? [];

check('one change set labelled "Setup wizard"', length(diff) > 0 && !length(filter(diff, (c) => c.label != 'Setup wizard')), diff);
check('earlier staged change dropped', !length(filter(diff, (c) => c.option == 'description')), diff);
check('no password in the staged changes', index(sprintf('%J', diff), PASSWORD) < 0);
check('held file is private', match(sh('ls -l /var/run/orbo/wizard.json'), /^-rw-------/) != null, sh('ls -l /var/run/orbo/'));
check('status: pending', wizard(A, 'status').data?.pending == true);

r = wizard(A, 'finish');
check('finish refused while staged', r.rc == 9 && r.data?.error?.kind == 'conflict', r);
check('password untouched before Keep', readfile('/etc/shadow') == original.shadow);

st = apply_and_settle(A);
check('no required check failed', st?.state == 'confirming' && !length(filter(st?.checks ?? [], (c) => c.status == 'fail')), st);
check('the plan is live while confirming', committed('system', sys, 'hostname') == 'orbo-ci');

r = wizard(A, 'finish');
check('finish refused while confirming', r.data?.error?.kind == 'conflict', r);

st = apply(A, 'keep');
check('keep', st?.last?.outcome == 'kept', st);

check('UCI: system', committed('system', sys, 'hostname') == 'orbo-ci' && committed('system', sys, 'zonename') == 'Europe/Paris' &&
	committed('system', sys, 'timezone') == 'CET-1CEST,M3.5.0,M10.5.0/3', cursor().get_all('system', sys));
check('UCI: dhcp lease time', committed('dhcp', 'lan', 'leasetime') == '6h', committed('dhcp', 'lan', 'leasetime'));
check('UCI: uplink name and metric', committed('orbo', 'wan', 'name') == 'QEMU uplink' && committed('network', 'wan', 'metric') == '10');
check('UCI: orbo.main', committed('orbo', 'main', 'theme') == 'dark' && committed('orbo', 'main', 'update_check') == '0');
check('UCI: LAN address unchanged (same form)', sprintf('%J', committed('network', 'lan', 'ipaddr')) == sprintf('%J', original.lan_ipaddr), [committed('network', 'lan', 'ipaddr'), original.lan_ipaddr]);

r = wizard(A, 'finish');
check('finish after Keep', r.rc == 0 && r.data?.configured == true && r.data?.pending == false && r.data?.finished_at > 0, r);
check('root password changed', readfile('/etc/shadow') != original.shadow);

const login = conn.call('session', 'login', { username: 'root', password: PASSWORD, timeout: 60 });

check('root can log in with the new password', login?.ubus_rpc_session != null, login);

if (login?.ubus_rpc_session)
	conn.call('session', 'destroy', { ubus_rpc_session: login.ubus_rpc_session });
check('SSH keys kept', readfile('/etc/dropbear/authorized_keys') == original.keys || index(readfile('/etc/dropbear/authorized_keys'), trim(original.keys)) >= 0);
check('orbo.main.configured = 1', committed('orbo', 'main', 'configured') == '1');
check('finish: nothing held any more', wizard(A, 'finish').data?.error?.kind == 'not-found');

/* 3. revert path ─────────────────────────────────────────────────────── */

const again = json(sprintf('%J', full));

delete again.admin.password;
again.system.hostname = 'orbo-revert';
again.lan.dhcp.leasetime = 3;

r = wizard(A, 'stage', { plan: again });
check('stage a second plan', r.data?.state == 'staged', r);

st = apply_and_settle(A);
check('second plan live while confirming', committed('system', sys, 'hostname') == 'orbo-revert');

st = apply(A, 'revert');
check('revert: staged again', st?.state == 'staged' && st?.last?.outcome == 'reverted', st);
check('revert: config back as before', committed('system', sys, 'hostname') == 'orbo-ci' && committed('dhcp', 'lan', 'leasetime') == '6h');

r = wizard(A, 'finish');
check('finish refused after revert', r.data?.error?.kind == 'conflict', r);

apply(A, 'discard');
check('discarded', apply(A, 'status')?.state == 'idle');

/* 4. restore the backup taken at the start ───────────────────────────── */

r = wizard(A, 'restore', { archive: 'bm90IGEgYmFja3Vw' });
check('restore refuses something that is not a backup', r.rc == 2 && r.data?.error?.fields?.archive == 'bad-value', r);

// Straight over ubus: uhttpd-mod-ubus caps a request body at 64 KiB.
const restored = conn.call('orbo.wizard', 'restore', { archive: b64enc(readfile(BACKUP)), ubus_rpc_session: A });

check('restore stages the backup', restored?.status?.state == 'staged' && 'system' in (restored?.configs ?? []) && 'network' in (restored?.configs ?? []), restored ?? conn.error());
check('restore lists the rest as skipped', length(filter(restored?.skipped ?? [], (p) => match(p, /etc\/config\/(uhttpd|rpcd)$/))) >= 1, restored?.skipped);
check('restore is one change set', !length(filter(apply(A, 'diff')?.changes ?? [], (c) => c.label != 'Restore from backup')));

st = apply_and_settle(A);
check('restore: no required check failed', !length(filter(st?.checks ?? [], (c) => c.status == 'fail')), st);
st = apply(A, 'keep');
check('restore: kept', st?.last?.outcome == 'kept', st);

check('back to the original hostname and zone', committed('system', first_section('system', 'system'), 'hostname') == original.hostname &&
	committed('system', first_section('system', 'system'), 'zonename') == original.zonename);
check('back to the original lease time', committed('dhcp', 'lan', 'leasetime') == original.lan_leasetime);
check('wizard sections gone', committed('orbo', 'wan') == null);

/* 5. mesh node: roaming settings and backhaul channel from the ticket ── */

const RADIO = 'orbotest5g';
const TICKET_FILE = '/var/run/orbo/mesh-join.json';
const had_wireless = !!access('/etc/config/wireless');

if (!had_wireless)
	writefile('/etc/config/wireless', '');

let c = cursor();

c.set('wireless', RADIO, 'wifi-device');
c.set('wireless', RADIO, 'type', 'mac80211');
c.set('wireless', RADIO, 'band', '5g');
c.set('wireless', RADIO, 'channel', '36');
c.set('wireless', RADIO, 'disabled', '1');
c.commit('wireless');

mkdir('/var/run/orbo', 0700);
writefile(TICKET_FILE, sprintf('%J', {
	mesh_id: 'orbo-ci-main-1a2b', ticket: 'ci-ticket-117', expires: time() + 600, mesh_key: 'ci-mesh-key-0123456789abcdefghij',
	main: { hostname: 'ci-main', address: '192.168.1.1' },
	wifi: {
		country: 'FR',
		networks: [{ network: 'lan', enabled: true, ssid: 'Orbo-CI', key: 'maple-harbor-7319', encryption: 'sae-mixed', bands: ['5g'] }],
		roaming: {
			usteer: { network: 'lan', min_snr: '20', roam_scan_snr: '-65' },
			ap: { ieee80211r: '1', mobility_domain: '4f57', ieee80211k: '1', ieee80211v: '1', bss_transition: '1' },
		},
		mesh: { band: '5g', channel: '44', htmode: 'HE80' },
	},
}));

const node = {
	admin: { ssh: plan?.admin?.ssh ?? { key_only: false, keys: [] } },
	system: { hostname: 'orbo-node', zonename: 'UTC', update_check: false, theme: 'system' },
	mesh: { mode: 'node', mesh_id: 'orbo-ci-main-1a2b', ticket: 'ci-ticket-117', backhaul: 'wireless' },
};

v = wizard(A, 'validate', { plan: node }).data;
check('node plan validates', v?.valid == true, v?.errors);

r = wizard(A, 'stage', { plan: node });
check('node plan staged', r.rc == 0 && r.data?.state == 'staged', r);

const nd = apply(A, 'diff')?.changes ?? [];
const has = (config, section, option, value) =>
	length(filter(nd, (x) => x.config == config && (section == null || x.section == section) && x.option == option && sprintf('%J', x.value) == sprintf('%J', value))) > 0;

check('node: radio on the backhaul channel', has('wireless', RADIO, 'channel', '44'), nd);
check('node: 802.11s backhaul on that radio', has('wireless', 'mesh0', 'device', RADIO) && has('wireless', 'mesh0', 'mode', 'mesh'), nd);
check('node: 802.11r/k/v on the home access point', has('wireless', 'home_5g', 'ieee80211r', '1') && has('wireless', 'home_5g', 'mobility_domain', '4f57') &&
	has('wireless', 'home_5g', 'ieee80211k', '1') && has('wireless', 'home_5g', 'bss_transition', '1'), nd);
check('node: usteer settings of the main router', has('usteer', null, 'min_snr', '20') && has('usteer', null, 'roam_scan_snr', '-65'), nd);
check('node: one "Setup wizard" change set', length(nd) > 0 && !length(filter(nd, (x) => x.label != 'Setup wizard')));

apply(A, 'discard');
check('node plan discarded', apply(A, 'status')?.state == 'idle');

unlink(TICKET_FILE);
unlink('/var/run/orbo/wizard.json');
c = cursor();
c.delete('wireless', RADIO);
c.commit('wireless');

if (!had_wireless)
	unlink('/etc/config/wireless');

// Leave the VM as it was: the original root password, not-yet-configured marker.
writefile('/etc/shadow', original.shadow);
unlink(BACKUP);
conn.call('session', 'destroy', { ubus_rpc_session: A });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
