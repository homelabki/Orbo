#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/poe.uc`, exit 0 = pass.
//
// Power over Ethernet (#402) with the real rpcd, uci, procd and cron. The image has no PoE hardware: a stand-in
// for realtek-poe answers ubus `poe`, run by procd with the init script of the real package (its trigger on
// /etc/config/poe is what makes a safe apply, and its rollback, reach the ports). Like the real one it ignores
// `manage` for a port its config turns off, and answers status 12 when it worked (versions before 1.3.2).

import * as ubus from 'ubus';
import { popen, readfile, writefile, unlink, stat } from 'fs';
import * as E from 'orbo.poe';

const conn = ubus.connect(null, 60);
const DAEMON = '/tmp/orbo-poe-test.uc', LOG = '/tmp/orbo-poe-test.log', INIT = '/etc/init.d/poe', CONFIG = '/etc/config/poe';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r'), out = p.read('all'), rc = p.close();
	return { rc, out: trim(out ?? '') };
}

function wait_for(pred, seconds) {
	for (let i = 0; i < (seconds ?? 20) * 2; i++) {
		if (pred())
			return true;

		sleep(500);
	}

	return false;
}

const power = (port) => conn.call('poe', 'info', {})?.ports?.[port]?.status;

if (stat(INIT) || stat(CONFIG)) {
	print('ok   PoE is installed here: this test would replace it, skipped\n');
	exit(0);
}

check('without PoE: nothing to show', conn.call('orbo.poe', 'status', {})?.available === false, conn.error());
check('cron line', index(readfile('/etc/crontabs/root') ?? '', '[ ! -e /var/run/orbo/poe ] || /usr/libexec/orbo-poe tick') >= 0);

writefile(DAEMON, `
import * as ubus from 'ubus';
import * as uloop from 'uloop';
import { cursor } from 'uci';
import { open } from 'fs';

uloop.init();

const conn = ubus.connect();
const on = {}, seen = {};
const enabled = () => {
	const out = {};
	cursor().foreach('poe', 'port', (s) => { out[s.name] = s.enable == '1'; });
	return out;
};
const log = (s) => { const f = open('${LOG}', 'a'); f.write(s + '\\n'); f.close(); };
const reload = () => { for (let p, e in enabled()) on[p] = e; };

reload();
conn.publish('poe', {
	info: { args: {}, call: () => {
		const ports = {};
		for (let p in keys(on))
			ports[p] = seen[p] == null ? { priority: 0, status: 'unknown' } : seen[p] ? { priority: 0, mode: 'PoE+', status: 'Delivering power', consumption: 4.5 } : { priority: 0, status: 'Disabled' };
		return { firmware: 'v8.1', budget: 65, consumption: 4.5, ports };
	} },
	manage: { args: { port: '', enable: true }, call: (req) => {
		log(req.args.port + (req.args.enable ? ' on' : ' off'));
		if (!enabled()[req.args.port])
			return 0;
		on[req.args.port] = req.args.enable;
		return 12;
	} },
	reload: { args: {}, call: () => { log('reload'); reload(); return 0; } },
});

let poll;
poll = () => { for (let p, v in on) seen[p] = v; uloop.timer(2000, poll); };
poll();
uloop.run();
`);
writefile(CONFIG, `
config global
	option budget '65'

config port
	option name 'lan7'
	option id '7'
	option enable '1'

config port
	option name 'lan8'
	option id '8'
	option enable '1'
`);
writefile(INIT, `#!/bin/sh /etc/rc.common
START=80
USE_PROCD=1
service_triggers() {
	procd_add_config_trigger "config.change" "poe" ubus call poe reload
}
start_service() {
	procd_open_instance
	procd_set_param command /usr/bin/ucode ${DAEMON}
	procd_set_param respawn
	procd_set_param stderr 1
	procd_close_instance
}
`);
sh(`chmod 755 ${INIT}; rm -f ${LOG}; ${INIT} start`);

const sid = conn.call('session', 'create', { timeout: 600 }).ubus_rpc_session;

conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['poe', 'read'], ['poe', 'write'], ['orbo', 'read'], ['network', 'read']] });
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*'], ['orbo.ports', '*'], ['orbo.poe', '*']] });

const call = (object, method, args) => conn.call(object, method, { ...(args ?? {}), ubus_rpc_session: sid });
const poe = (method, args) => call('orbo.poe', method, args);

try {
	check('the stand-in runs', wait_for(() => power('lan7') == 'Delivering power'), sh(`${INIT} status; logread | tail -n 5`));

	let r = poe('status');

	check('status', r?.available === true && r.budget == 65 && r.used == 4.5 && r.ports?.lan7?.state == 'on' && r.ports.lan7.enabled === true, r ?? conn.error());

	/* ── off for good, through safe apply ───────────────────────────── */

	r = poe('setPort', { port: 'lan7', enabled: false });
	check('a port nothing is known about asks first', r?.error || r == null, r);
	r = poe('setPort', { port: 'lan7', enabled: false, force: true });
	check('staged', r?.state == 'staged' && power('lan7') == 'Delivering power', r ?? conn.error());
	call('orbo.apply', 'apply', { timeout: 60 });
	check('off after the apply', wait_for(() => power('lan7') == 'Disabled'), conn.call('poe', 'info', {}));
	check('the other port stays on', power('lan8') == 'Delivering power');
	call('orbo.apply', 'revert');
	check('reverted: power is back', wait_for(() => power('lan7') == 'Delivering power'), conn.call('poe', 'info', {}));
	call('orbo.apply', 'discard');

	/* ── restart ────────────────────────────────────────────────────── */

	unlink(LOG);
	r = poe('restart', { port: 'lan8', force: true });
	check('restart accepted', r?.available === true, r ?? conn.error());
	check('says it is restarting', poe('status')?.ports?.lan8?.restarting === true);
	check('goes off', wait_for(() => power('lan8') == 'Disabled', 10));
	check('comes back on', wait_for(() => power('lan8') == 'Delivering power', 30));
	check('nothing left', wait_for(() => !stat(E.DIR), 10), sh(`ls -l ${E.DIR}`));
	check('only this port was touched', trim(readfile(LOG) ?? '') == 'lan8 off\nlan8 on', readfile(LOG));

	/* ── the job is killed with the power off: the real cron ────────── */

	poe('restart', { port: 'lan8', force: true });
	check('off again', wait_for(() => power('lan8') == 'Disabled', 10));
	sh("kill -9 $(pgrep -f 'orbo-poe restart lan8')");
	check('killed', sh("pgrep -f 'orbo-poe restart lan8'").rc != 0);
	sleep(12000);
	check('still off', power('lan8') == 'Disabled');
	check('cron turns it on', wait_for(() => power('lan8') == 'Delivering power', 130), sh(`ls -l ${E.DIR}; logread | grep -v dropbear | tail -n 10`));
	check('and is done', wait_for(() => !stat(E.DIR), 15), sh(`ls -l ${E.DIR}`));
}
catch (e) {
	check(`no exception: ${e}`, false, e.stacktrace);
}

/* ── clean up ────────────────────────────────────────────────────────── */

call('orbo.apply', 'revert');
call('orbo.apply', 'discard');
conn.call('session', 'destroy', { ubus_rpc_session: sid });
sh(`${INIT} stop; rm -rf ${INIT} ${CONFIG} ${DAEMON} ${LOG} ${E.DIR}`);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
