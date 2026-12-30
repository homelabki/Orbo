#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/qos.uc`, exit 0 = pass.
//
// QoS screen (#60): the smart queue is staged into /etc/config/sqm through orbo.apply, like the UI
// does, applied with rollback and kept; sqm-scripts then shapes the WAN device with cake. Turning it
// off the same way removes the shaper. Restores the original sqm config at the end.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen } from 'fs';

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

function wait_until(fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sh('sleep 1');
	}

	return null;
}

const s = conn.call('session', 'create', { timeout: 600 });
const sid = s.ubus_rpc_session;
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['sqm', 'read'], ['sqm', 'write']] });

function apply(method, args) {
	return conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
}

/** stage → apply → wait for the checks → keep; true when kept. */
function stage_and_keep(ops) {
	let st = apply('stage', { ops, label: 'Smart queue' });

	if (!check('staged', st?.state == 'staged', st ?? conn.error()))
		return false;

	st = apply('apply', { timeout: 60 });
	check('confirming', st?.state == 'confirming', st);
	wait_until(() => {
		const x = apply('status');
		return x?.state != 'confirming' || !length(filter(x?.checks ?? [], (c) => c.status == 'pending'));
	}, 40);
	st = apply('keep');

	return check('kept', st?.state == 'idle' && st?.last?.outcome == 'kept', st);
}

const dump = conn.call('network.interface', 'dump') ?? {};
const wan = filter(dump.interface ?? [], (i) => i.interface == 'wan')[0];
const dev = wan?.l3_device ?? wan?.device;

check('the VM has a WAN device', dev != null, dump);
check('sqm-scripts is installed (router packages, #403)', length(sh('ls /etc/init.d/sqm 2>/dev/null')) > 0);

const before = cursor().get_all('sqm');

let ok = stage_and_keep([
	{ op: 'add', config: 'sqm', type: 'queue', name: 'orbo_qos_test', values: {
		enabled: '1', interface: dev, download: '50000', upload: '10000', qdisc: 'cake',
		script: 'piece_of_cake.qos', linklayer: 'ethernet', overhead: '44', verbosity: '5',
	} },
]);

check('the queue is committed', cursor().get('sqm', 'orbo_qos_test', 'enabled') == '1');

const shaped = ok && wait_until(() => index(sh(`tc qdisc show dev ${dev} 2>&1`), 'cake') >= 0, 30);
check(`cake shapes ${dev}`, shaped, [sh(`tc qdisc show dev ${dev} 2>&1`), sh('logread | grep -i sqm | tail -20')]);

ok = stage_and_keep([{ op: 'set', config: 'sqm', section: 'orbo_qos_test', values: { enabled: '0' } }]);

const gone = ok && wait_until(() => index(sh(`tc qdisc show dev ${dev} 2>&1`), 'cake') < 0, 30);
check('turning it off removes the shaper', gone, sh(`tc qdisc show dev ${dev} 2>&1`));

// Leave the config as it was.
const c = cursor();
c.delete('sqm', 'orbo_qos_test');
c.commit('sqm');
check('original sqm sections untouched', sprintf('%J', sort(keys(cursor().get_all('sqm') ?? {}))) == sprintf('%J', sort(keys(before ?? {}))));

conn.call('session', 'destroy', { ubus_rpc_session: sid });
printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
