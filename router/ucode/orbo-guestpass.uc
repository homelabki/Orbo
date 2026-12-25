// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.guestpass` (#359, docs/api.md): guest Wi-Fi access that ends by itself.
//
//   status  the pass and the time left, whether one can be made
//   start   a new password for the guest Wi-Fi and the pass, staged into the caller's safe apply
//   end     ends the pass now, in the background (router/libexec/orbo-guestpass)
//
// Pure logic in router/lib/orbo/guestpass.uc. No answer holds the password: it is in the Wi-Fi settings.

'use strict';

import { readfile, open, rename, mkdir, access } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as G from 'orbo.guestpass';
import * as U from 'orbo.uciops';
import { is_client } from 'orbo.mesh';
import { FILE as SYNC_FILE } from 'orbo.wifisync';
import { parse_tz, gmtoff } from 'orbo.parental';
import { files } from 'orbo.files';
import * as R from 'orbo.rpc';

const RUNNER = '/usr/libexec/orbo-guestpass';

const F = files({ readfile, open, rename, mkdir });
const handler = R.deferred('orbo.guestpass');
const C = R.caller(connect, 10, R.attempt('orbo.guestpass'));

function configs() {
	const c = cursor(), cfg = {};

	for (let n in ['wireless', 'orbo'])
		cfg[n] = c.get_all(n) ?? {};

	return cfg;
}

const synced = () => length(filter(G.CLOCK, (f) => access(f))) > 0;
/** This router copies the Wi-Fi of another one (#354): a pass made here would be put back. */
const follows = (cfg) => is_client(cfg) && F.load(SYNC_FILE)?.link != null;

function status_of(cfg) {
	const env = {
		boot: trim(readfile('/proc/sys/kernel/random/boot_id') ?? ''), mono: clock(true)[0], now: time(), synced: synced(),
	};
	const e = G.start_errors(cfg, { hours: 1, end: 'off' }, env.synced, follows(cfg));
	const pass = G.view(cfg, F.load(G.STATE), env, F.load(G.RUN), readfile(G.END));

	return {
		ready: e == null, clock: env.synced,
		...(e ? { reason: e.role ? 'follower' : e.guest == 'unsupported' ? 'unsupported' : 'no-guest' } : {}),
		...(pass ? { pass } : {}),
	};
}

function m_status(ctx) {
	R.respond(ctx, status_of(configs()));
}

function timezone() {
	let tz = null;

	cursor().foreach('system', 'system', (s) => {
		tz ??= s.timezone;
	});

	return parse_tz(tz ?? 'UTC0');
}

function m_start(ctx, args) {
	if (!R.need_session(ctx))
		return;

	const cfg = {};

	const build = () => {
		const ok = synced(), bad = G.start_errors(cfg, args, ok, follows(cfg));

		if (bad)
			return R.fail(ctx, 'invalid', 'nothing was staged', bad);

		const raw = readfile('/dev/urandom', 80) ?? '';
		const key = G.password(substr(raw, 8));

		if (!key)
			return R.fail(ctx, 'unknown', 'no random bytes');

		const now = time(), p = { id: hexenc(substr(raw, 0, 8)), end: args.end };

		if (args.weekend) {
			const tz = timezone();

			p.until = G.weekend_end(now, (t) => gmtoff(tz, t));
			p.seconds = p.until - now;
		}
		else {
			p.seconds = args.hours * 3600;

			if (ok)
				p.until = now + p.seconds;
		}

		const b = U.builder(cfg);

		G.start_ops(b, p, key);
		C.relay(ctx, 'stage', { ops: b.ops(), label: args.weekend ? 'Guest access for the weekend' : `Guest access for ${args.hours} h` });
	};

	// The caller's view: committed and staged.
	function read(names) {
		if (!length(names))
			return build();

		C.acall(ctx, 'uci', 'get', { config: names[0], ubus_rpc_session: ctx.sid }, (rc, data) => {
			if (rc == UBUS_STATUS_PERMISSION_DENIED)
				return R.fail(ctx, 'permission-denied', `uci get ${names[0]} denied`);

			cfg[names[0]] = data?.values ?? {};
			read(slice(names, 1));
		});
	}

	read(['wireless', 'orbo']);
}

function m_end(ctx) {
	const cfg = configs(), p = G.pass_of(cfg);

	if (!p)
		return R.fail(ctx, 'not-found', 'no guest access to end');

	mkdir('/etc/orbo', 0700);

	const f = open(G.END, 'w', 0600);

	if (!f)
		return R.fail(ctx, 'unknown', `cannot write ${G.END}`);

	f.write(p.id);
	f.close();
	system(`${RUNNER} tick now </dev/null >/dev/null 2>&1 &`);
	R.respond(ctx, status_of(cfg));
}

return {
	'orbo.guestpass': {
		status: { args: {}, call: handler(m_status) },
		start: { args: { hours: 0, weekend: false, end: '' }, call: handler(m_start) },
		end: { args: {}, call: handler(m_end) },
	},
};
