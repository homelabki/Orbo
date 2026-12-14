// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.check` (#357, docs/api.md): "Why isn't it working?".
//
//   status  the last check, or the one running, and the last tool's output
//   start   runs the check: from the cable to a web page
//   tool    ping, traceroute or a DNS lookup of a chosen host
//
// Both start /usr/libexec/orbo-check in the background (a method must not keep rpcd waiting); the screen
// polls status. Nothing runs unless asked. Rules and commands in router/lib/orbo/check.uc.

'use strict';

import * as fs from 'fs';
import * as K from 'orbo.check';
import { files } from 'orbo.files';
import * as R from 'orbo.rpc';

const DIR = getenv('ORBO_CHECK_DIR') ?? K.DIR;
const RUNNER = '/usr/libexec/orbo-check';

const F = files(fs);
const guard = R.guard('orbo.check');

const load = (name) => F.load(`${DIR}/${name}.json`);
const view = () => K.view(load('run'), load('tool'), fs.readfile(`${DIR}/tool.out`), time());

function launch(name, state) {
	fs.mkdir('/tmp/orbo', 0700);
	fs.mkdir(DIR, 0700);

	if (!F.save(`${DIR}/${name}.json`, state))
		return false;

	system(`${RUNNER} ${name} </dev/null >/dev/null 2>&1 &`);

	return true;
}

function m_start(req) {
	// Already running (another tab): its results are the answer.
	if (!K.running(load('run'), time()) && !launch('run', { started: time(), steps: {} }))
		return R.fail(req, 'unknown', `cannot write in ${DIR}`);

	return view();
}

function m_tool(req, args) {
	const bad = {};

	if (!(args.kind in K.TOOLS))
		bad.kind = 'bad-value';

	if (!length(args.host ?? ''))
		bad.host = 'required';
	else if (!K.valid_host(args.host))
		bad.host = 'bad-value';

	if (length(bad))
		return R.fail(req, 'invalid', 'nothing was run', bad);

	if (K.running(load('tool'), time()))
		return R.fail(req, 'conflict', 'a test is still running');

	fs.unlink(`${DIR}/tool.out`);

	if (!launch('tool', { kind: args.kind, host: args.host, started: time() }))
		return R.fail(req, 'unknown', `cannot write in ${DIR}`);

	return view();
}

return {
	'orbo.check': {
		status: { args: {}, call: guard(() => view()) },
		start: { args: {}, call: guard(m_start) },
		tool: { args: { kind: '', host: '' }, call: guard(m_tool) },
	},
};
