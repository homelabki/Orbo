// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Safe apply without anybody to press Keep: a network change made by a script (Home Assistant's commands
// #258, the Wi-Fi sync of access points #354). Like a change from the browser it is staged, applied with
// rpcd's rollback timer, then kept only when the health checks pass and the caller's proof holds (the
// broker, the main router still answers); otherwise it is undone.
// Runs in one-shot scripts, never inside rpcd (its calls are synchronous).
// Installed as /usr/share/ucode/orbo/unattended.uc, imported as 'orbo.unattended'.

'use strict';

/**
 * Whether to keep the applied change set, from `orbo.apply status` and whether the proof holds after the
 * change: 'keep', 'wait', 'revert' or 'gone'. Kept only once no health check is pending or failing (5 s at
 * least) and the proof holds: the same as a browser that can still press Keep. Never kept when time runs
 * out: rpcd's timer (or this 'revert') undoes it.
 */
function verdict(st, proof, elapsed) {
	if (st?.state != 'confirming')
		return 'gone';

	for (let c in st.checks ?? [])
		if (c.status == 'fail')
			return 'revert';

	const pending = length(filter(st.checks ?? [], (c) => c.status == 'pending')) > 0;

	if (!pending && elapsed >= 5 && proof)
		return 'keep';

	if ((st.seconds_left ?? 0) <= 5)
		return 'revert';

	return 'wait';
}

/**
 * Stages (`stage(sid)`: true when something was), applies with a rollback after `timeout` seconds, and
 * keeps or reverts, with an rpcd session of its own that has rights on `configs` only. `call(object, method,
 * args)` is a ubus call answering null on error; `proof()` is asked once the checks pass.
 * Returns 'kept', 'refused' (nothing applied: nothing staged, or another change waiting for Keep),
 * 'reverted' or 'gone' (rolled back by rpcd, or no answer).
 * `routine` (#360): a change that comes back every day, not worth a copy of /etc/config each time.
 */
function safe_apply(call, configs, stage, proof, timeout, routine) {
	timeout ??= 60;

	const sid = call('session', 'create', { timeout: 600 })?.ubus_rpc_session;

	if (!sid)
		return 'refused';

	const objects = [];

	for (let c in configs)
		push(objects, [c, 'read'], [c, 'write']);

	call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });

	const done = (r) => {
		call('session', 'destroy', { ubus_rpc_session: sid });
		return r;
	};

	if (!stage(sid) || !call('orbo.apply', 'apply', { ubus_rpc_session: sid, timeout, ...(routine ? { routine } : {}) }))
		return done('refused');

	const t0 = clock(true)[0];

	for (let i = 0; i < timeout / 2 + 10; i++) {
		sleep(2000);

		const st = call('orbo.apply', 'status', { ubus_rpc_session: sid });
		const elapsed = clock(true)[0] - t0;
		const settled = st?.state == 'confirming' && elapsed >= 5 &&
			!length(filter(st.checks ?? [], (c) => c.status == 'pending' || c.status == 'fail'));
		const v = verdict(st, settled ? proof() : false, elapsed);

		if (v == 'keep')
			return done(call('orbo.apply', 'keep', { ubus_rpc_session: sid }) ? 'kept' : 'gone');

		if (v == 'revert') {
			call('orbo.apply', 'revert', { ubus_rpc_session: sid });
			return done('reverted');
		}

		if (v == 'gone')
			return done('gone');
	}

	return done('gone');
}

export { verdict, safe_apply };
