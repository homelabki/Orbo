// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.wifischedule` (#360, docs/api.md): hours and days when a Wi-Fi network
// is off.
//
//   status     the networks with a schedule: off by it now, until when, next off time
//   override   "On until tomorrow": skips the current or next off time (or follows the schedule again)
//
// The schedules themselves are `wifi_schedule` sections of /etc/config/orbo, staged by the browser like any
// other setting. The cron job router/libexec/orbo-wifischedule turns the networks on and off; `override` asks
// it to run now. Logic in router/lib/orbo/wifischedule.uc.

'use strict';

import { readfile, open, rename, mkdir, stat, rmdir, popen } from 'fs';
import { cursor } from 'uci';
import * as S from 'orbo.wifischedule';
import { parse_tz } from 'orbo.parental';
import { is_client } from 'orbo.mesh';
import { files } from 'orbo.files';
import * as R from 'orbo.rpc';

const RUNNER = '/usr/libexec/orbo-wifischedule';

const F = files({ readfile, open, rename, mkdir, stat, rmdir, popen });
const plain = R.guard('orbo.wifischedule');

function configs() {
	const c = cursor(), cfg = {};

	for (let n in ['orbo', 'wireless', 'system'])
		cfg[n] = c.get_all(n) ?? {};

	return cfg;
}

function env_of(cfg) {
	return {
		now: time(),
		tz: parse_tz(filter(values(cfg.system), (s) => s['.type'] == 'system')[0]?.timezone),
		clock: length(filter(S.CLOCK_FILES, (f) => stat(f))) > 0,
		requests: F.load(S.REQUEST),
	};
}

function view(cfg) {
	const out = S.view(cfg, F.load(S.FILE), F.load(S.RUN), env_of(cfg));
	const zone = filter(values(cfg.system), (s) => s['.type'] == 'system')[0]?.zonename;

	if (type(zone) == 'string')
		out.zonename = replace(zone, ' ', '_');	// LuCI writes "America/New York"

	return out;
}

const m_status = () => view(configs());

function m_override(req, args) {
	const cfg = configs(), env = env_of(cfg);
	const n = length(args.iface ?? '') ? S.network_of(cfg, args.iface) : null;

	if (!n || !length(n.schedules))
		return R.fail(req, 'not-found', 'no Wi-Fi network with a schedule has this access point', { iface: 'not-found' });

	if (is_client(cfg))
		return R.fail(req, 'invalid', 'the main router decides', { role: 'not-allowed' });

	if (args.on && S.when(n.schedules, env.now, env.tz).skip == null)
		return R.fail(req, 'invalid', 'no off time within a day', { iface: 'bad-value' });

	mkdir('/var/run/orbo', 0700);

	if (!F.save(S.REQUEST, { ...(env.requests ?? {}), [args.iface]: args.on ? 'on' : 'auto' }))
		return R.fail(req, 'unknown', `cannot write ${S.REQUEST}`);

	system(`${RUNNER} tick now </dev/null >/dev/null 2>&1 &`);

	return view(cfg);
}

return {
	'orbo.wifischedule': {
		status: { args: {}, call: plain(m_status) },
		override: { args: { iface: '', on: false }, call: plain(m_override) },
	},
};
