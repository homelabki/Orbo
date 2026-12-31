// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Power over Ethernet (#402): router/lib/orbo/poe.uc, then the plugin (router/ucode/orbo-poe.uc) with the real
// orbo.apply, and the job (router/libexec/orbo-poe), against a stand-in for the realtek-poe daemon that behaves as
// its sources say: `info` is what the last poll (every 2 s) saw, `manage` does nothing for a port the config
// turns off, older versions answer status 12 to a `manage` that worked, a controller that hangs loses commands.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as E from 'orbo.poe';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const SID = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

/** As /etc/uci-defaults/30-poe writes it from board.json. */
const CFG = {
	cfg010001: { '.type': 'global', budget: '170' },
	cfg020002: { '.type': 'port', name: 'lan1', id: '1', enable: '1' },
	cfg030002: { '.type': 'port', name: 'lan2', id: '2', enable: '1' },
	cfg040002: { '.type': 'port', name: 'lan3', id: '3', enable: '0' },
};
const index_of = (cfg) => {
	let i = 0;
	const out = {};

	for (let n, s in cfg)
		out[n] = { ...s, '.name': n, '.index': i++ };

	return out;
};
const INFO = {
	firmware: 'v8.1', mcu: 'Nuvoton M058SAN Microcontroller', budget: 170, consumption: 11.2999,
	ports: {
		lan1: { priority: 0, mode: 'PoE+', status: 'Searching' },
		lan2: { priority: 0, mode: 'PoE+', status: 'Delivering power', consumption: 11.2999 },
		lan3: { priority: 0, status: 'Disabled' },
	},
};

/* ── pure logic ──────────────────────────────────────────────────────── */

test('view: ports, power, total and budget', () => {
	eq(E.view(INFO, index_of(CFG), []), {
		available: true,
		ports: {
			lan1: { enabled: true, state: 'searching', watts: 0.0, standard: 'PoE+' },
			lan2: { enabled: true, state: 'on', watts: 11.3, standard: 'PoE+' },
			lan3: { enabled: false, state: 'off', watts: 0.0 },
		},
		used: 11.3, budget: 170.0,
	});
	eq(E.view(INFO, index_of(CFG), ['lan2']).ports.lan2.restarting, true);
});

test('view: what is not known is not said', () => {
	eq(E.view(null, null, []), { available: false });
	eq(E.view({ firmware: 'v8.1', budget: 65, consumption: 0, ports: {} }, {}, []), { available: false }, 'no port: no PoE');

	const no_budget = index_of(CFG);

	delete no_budget.cfg010001.budget;
	eq('budget' in E.view({ ...INFO, budget: 31 }, no_budget, []), false, 'the daemon makes one up');

	const silent = E.view({ firmware: 'v0.0', budget: 170, consumption: 0, ports: { lan1: { priority: 0, status: 'unknown' } } }, index_of(CFG), []);

	eq(silent, { available: true, ports: { lan1: { enabled: true, state: 'unknown' } }, budget: 170.0 }, 'the controller has not answered');
	eq(E.view({ ...INFO, ports: { lan1: { status: 'Other fault' }, lan2: { status: 'Requesting power' }, lan3: { status: 'New words' } } }, {}, []).ports,
		{ lan1: { enabled: false, state: 'fault', watts: 0.0 }, lan2: { enabled: false, state: 'requesting', watts: 0.0 }, lan3: { enabled: false, state: 'unknown' } });
});

test('ops, names', () => {
	eq(E.enable_ops(index_of(CFG), 'lan2', false), [{ op: 'set', config: 'poe', section: 'cfg030002', values: { enable: '0' } }]);
	eq(E.enable_ops(index_of(CFG), 'lan2', true), []);
	eq(map(['lan1', 'eth0.1', '../x', '.x', 'a b', '', null, 'x;reboot'], (n) => E.valid_name(n)), [true, true, false, false, false, false, false, false]);
});

test('risk', () => {
	const ports = [{ device: 'lan1', uplink: true }, { device: 'lan2', is_request_port: true }, { device: 'lan3', is_request_port: false }];

	eq(map(['lan1', 'lan2', 'lan3'], (d) => E.risk(ports, d)), ['uplink-port', 'request-port', null]);
	eq([E.risk(null, 'lan3'), E.risk([{ device: 'lan3' }], 'lan3')], ['unchecked', 'unchecked']);
});

/* ── the daemon ──────────────────────────────────────────────────────── */

let mono = 1000, F = null, die_at = null;

function daemon(cfg) {
	const D = { on: {}, seen: {}, polled: mono, calls: [], rc: 0 };

	D.reload = () => {
		for (let n, s in F.uciconf.poe)
			if (s['.type'] == 'port')
				D.on[s.name] = s.enable == '1';
	};
	D.poll = () => {
		if (!D.hung)
			D.seen = { ...D.on };
	};
	D.call = (method, args) => {
		// Killed: nothing the script would do after that happens.
		if (die_at != null && mono >= die_at)
			die('killed');

		if (D.gone)
			return [4, null];

		if (method == 'info') {
			const ports = {};

			for (let d in keys(D.on))
				ports[d] = D.seen[d] == null ? { priority: 0, status: 'unknown' }
					: D.seen[d] ? { priority: 0, status: 'Delivering power', consumption: 5.5 } : { priority: 0, status: 'Disabled' };

			return [0, { firmware: 'v8.1', budget: 170, consumption: 11, ports }];
		}

		push(D.calls, method == 'manage' ? `${args.port} ${args.enable ? 'on' : 'off'}` : method);

		if (D.hung)
			return [0, null];

		if (method == 'reload')
			D.reload();
		else if (length(filter(values(F.uciconf.poe), (s) => s.name == args.port && s.enable == '1')))
			D.on[args.port] = args.enable;

		return [D.rc, null];
	};

	return D;
}

function list_dir() {
	const names = [];

	for (let p in keys(F.files))
		if (index(p, `${E.DIR}/`) == 0)
			push(names, substr(p, length(E.DIR) + 1));

	F.listings = length(names) ? { [E.DIR]: names } : {};
}

global.clock = () => [int(mono), 0];
global.time = () => 1795350000 + int(mono);
global.warn = (s) => match(s, /not confirmed|killed/) ? 0 : print(s);
global.system = (cmd) => { push(F.system, cmd); return 0; };
global.sleep = (ms) => {
	for (let i = 0; i < ms / 1000; i++) {
		if (die_at != null && mono >= die_at)
			die('killed');

		mono++;
		F.on_second?.();

		if (mono - F.D.polled >= 2) {
			F.D.polled = mono;
			F.D.poll();
		}
	}

	list_dir();
	return true;
};
global.ORBO_POE_TEST = true;

const dir = sourcepath(0, true) + '/../../';

global.FAKE = F = make();

const apply = loadfile(dir + 'ucode/orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + 'ucode/orbo-poe.uc')()['orbo.poe'];
const job = loadfile(dir + 'libexec/orbo-poe')();

function device(ports) {
	global.FAKE = F = make();
	F.committed = { poe: json(sprintf('%J', CFG)) };
	F.uciconf = { poe: json(sprintf('%J', CFG)), uhttpd: { orbo: { '.type': 'uhttpd', listen_http: ['0.0.0.0:8888'] } } };
	F.dump = { interface: [] };
	F.system = [];
	F.D = daemon();
	F.D.reload();
	F.D.poll();
	F.serve('orbo.apply', apply);
	F.deferred = {
		poe: (method, args, cb) => { const r = F.D.call(method, args); cb(r[0], r[1]); },
		'orbo.ports': (method, args, cb) => ports ? cb(0, { ports }) : cb(9, null),
	};

	F.objects['poe.info'] = (args) => F.D.call('info', args)[1];
	F.objects['poe.manage'] = (args) => F.D.call('manage', args)[1];
	F.objects['poe.reload'] = (args) => F.D.call('reload', args)[1];

	list_dir();
	return F;
}

const PORTS = [{ device: 'lan1', uplink: true, is_request_port: false }, { device: 'lan2', is_request_port: false }, { device: 'lan4', is_request_port: true }];

function call(method, args) {
	const out = [];

	list_dir();
	api[method].call({ args: { ...(args ?? {}), ubus_rpc_session: SID }, reply: (data, code) => push(out, [code ?? 0, data]), defer: () => 'deferred' });
	F.flush();
	eq(length(out), 1, 'one reply');
	list_dir();

	return out[0];
}

const fields = (r) => r[1]?.error?.fields;
const lit = () => join(' ', filter(sort(keys(F.D.on)), (d) => F.D.on[d]));

/* ── the plugin ──────────────────────────────────────────────────────── */

test('status: nothing without PoE hardware', () => {
	device(PORTS);
	eq(call('status')[1].ports.lan2, { enabled: true, state: 'on', watts: 5.5 });
	F.D.gone = true;
	eq(call('status'), [0, { available: false }]);
	eq(call('restart', { port: 'lan2' })[0], 4);
});

test('setPort: staged for safe apply, nothing cut yet', () => {
	device(PORTS);

	const r = call('setPort', { port: 'lan2', enabled: false });

	eq([r[0], r[1].state, F.delta[SID].poe], [0, 'staged', [['set', 'cfg030002', 'enable', '0']]]);
	eq([F.D.calls, lit()], [[], 'lan1 lan2']);
	eq(call('status')[1].ports.lan2.enabled, false, 'with what is staged');
	eq(call('setPort', { port: 'lan3', enabled: true })[1].state, 'staged');
	eq(call('setPort', { port: 'lan3', enabled: true })[0], 0, 'nothing to change');
	eq(fields(call('setPort', { port: 'lan9', enabled: true })), { port: 'not-found' });
	eq(fields(call('setPort', { port: 'lan2', enabled: 1 })), { enabled: 'bad-value' });
});

test('cutting the main router or the caller needs a yes, also when it cannot be checked', () => {
	device(PORTS);
	eq(fields(call('setPort', { port: 'lan1', enabled: false })), { port: 'uplink-port' });
	eq(fields(call('restart', { port: 'lan1' })), { port: 'uplink-port' });
	eq([F.system, F.delta[SID]?.poe], [[], null]);
	eq(call('setPort', { port: 'lan1', enabled: false, force: true })[1].state, 'staged');

	device([{ device: 'lan2', is_request_port: true }]);
	eq(fields(call('restart', { port: 'lan2' })), { port: 'request-port' });
	eq(call('restart', { port: 'lan2', force: true })[0], 0);

	device(null);
	eq(fields(call('restart', { port: 'lan2' })), { port: 'unchecked' });
	eq(call('setPort', { port: 'lan3', enabled: true })[0], 0, 'turning on is always fine');
});

test('restart: the file first, one at a time, not on a port that is off', () => {
	device(PORTS);

	const r = call('restart', { port: 'lan2' });

	eq([r[0], call('status')[1].ports.lan2.restarting], [0, true]);
	eq(F.system, ['/usr/libexec/orbo-poe restart lan2 </dev/null >/dev/null 2>&1 &']);
	eq(json(F.files[`${E.DIR}/lan2`]).due, int(mono) + E.DUE);
	eq(call('restart', { port: 'lan2' })[1].error.kind, 'conflict');
	eq(fields(call('restart', { port: 'lan3' })), { port: 'off' });
	eq(length(F.system), 1);
});

/* ── the job ─────────────────────────────────────────────────────────── */

const pending = () => length(filter(keys(F.files), (p) => index(p, E.DIR) == 0));

function started(rc) {
	device(PORTS);
	F.D.rc = rc ?? 0;
	call('restart', { port: 'lan2' });
}

test('job: off for some seconds, then on; other ports untouched; whatever status manage answers', () => {
	for (let rc in [0, 12]) {
		started(rc);

		let off = 0;

		F.on_second = () => {
			if (!F.D.on.lan2)
				off++;

			ok(F.D.on.lan1, 'lan1 stays on');
		};

		const t0 = mono;

		eq(job.restart('lan2'), 0);
		eq([F.D.calls, lit(), pending()], [['lan2 off', 'lan2 on'], 'lan1 lan2', 0]);
		ok(off >= E.OFF && off <= E.OFF + 5, `off for ${off} s`);
		ok(mono - t0 < E.DUE, 'done before cron may step in');
	}
});

test('job: killed at any moment, cron turns the port on', () => {
	let cut = 0;

	for (let at = 0; at < 16; at++) {
		started();
		die_at = mono + at;

		try {
			job.restart('lan2');
		}
		catch (e) {
		}

		die_at = null;
		cut += lit() == 'lan1' ? 1 : 0;

		for (let i = 0; i < 2; i++) {
			mono += 60;
			list_dir();
			job.tick();
		}

		eq([lit(), pending()], ['lan1 lan2', 0], `killed after ${at} s`);
	}

	ok(cut >= E.OFF, `${cut} of them while the power was off`);
});

test('cron: leaves a job at work alone; a file it cannot read is due', () => {
	started();
	F.D.on.lan2 = false;
	job.tick();
	eq([F.D.calls, pending()], [[], 1]);
	F.files[`${E.DIR}/lan2`] = '{ "du';
	job.tick();
	eq([lit(), pending()], ['lan1 lan2', 0]);
});

test('job: the controller hangs, then comes back: everything is sent again', () => {
	started();
	F.on_second = () => {
		if (!F.D.on.lan2)
			F.D.hung = true;
	};
	eq(job.restart('lan2'), 1);
	eq([lit(), pending()], ['lan1', 1], 'kept for the next minute');
	F.on_second = null;
	mono += 60;
	job.tick();
	eq(pending(), 1, 'an old "on" is no proof');
	F.D.hung = false;
	mono += 60;
	job.tick();
	eq(lit(), 'lan1 lan2');

	for (let i = 0; i < 10; i++) {
		mono += 60;
		job.tick();
	}

	eq([lit(), pending()], ['lan1 lan2', 0]);
});

test('job: the daemon restarts, or the port is turned off for good meanwhile', () => {
	started();
	F.on_second = () => {
		F.D.gone = !F.D.on.lan2;
	};
	job.restart('lan2');
	eq(pending(), 1);
	// procd starts it again: it applies its config.
	F.on_second = null;
	F.D.gone = false;
	F.D.reload();
	mono += 600;
	job.tick();
	eq([lit(), pending()], ['lan1 lan2', 0]);

	started();
	F.on_second = () => {
		if (!F.D.on.lan2)
			F.uciconf.poe.cfg030002.enable = '0';
	};
	eq(job.restart('lan2'), 0);
	eq([lit(), pending()], ['lan1', 0], 'stays off, as asked');
});

test('job: removal gives the power back now; odd names do nothing', () => {
	started();
	F.D.on.lan2 = false;
	job.release();
	eq([lit(), pending()], ['lan1 lan2', 0]);
	eq([job.restart('../../etc/passwd'), job.restart(null), job.restart('lan1')], [1, 1, 1], 'only what orbo.poe asked for');
	eq(lit(), 'lan1 lan2');
});

done();
