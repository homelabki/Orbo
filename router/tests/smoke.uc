// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Calls every read method of every orbo.* object once and times it (#403): none may fail, and none may
// come near rpcd's 30 s limit on a slow CPU. Run on the big-endian VM by tests/integration/small-device.sh:
//   ucode router/tests/smoke.uc

import * as ubus from 'ubus';

const conn = ubus.connect(null, 40);
/** Read methods that take no arguments. */
const READS = /^(status|list|get|getRoles|settings|summary|features|wanted|self|sensors|defaults|timezones|diff|space|quality|plan|survey|log|stats|history|series|health)$/;
/** `get` and the like that need an argument, or (two-step sign-in) a signed-in session: twostep.uc tests it. */
const SKIP = { 'orbo.clients': ['get'], 'orbo.twostep': ['status'] };
const LIMIT_MS = 15000;
let failures = 0, calls = 0;

for (let o in sort(filter(conn.list(), (n) => match(n, /^orbo\./)))) {
	const sig = conn.list(o);

	for (let m in sort(keys(type(sig) == 'array' ? sig[0] : sig))) {
		if (!match(m, READS) || index(SKIP[o] ?? [], m) >= 0)
			continue;

		const a = clock(true);
		const r = conn.call(o, m, {});
		const err = conn.error() ?? r?.error?.message;
		const b = clock(true);
		const ms = int((b[0] - a[0]) * 1000 + (b[1] - a[1]) / 1000000);
		const good = err == null && r != null && ms < LIMIT_MS;

		calls++;
		printf('%s %s %s (%d ms)%s\n', good ? 'ok  ' : 'FAIL', o, m, ms, err != null ? ` — ${err}` : '');

		if (!good)
			failures++;
	}
}

if (calls < 40) {
	printf('FAIL only %d calls: are the plugins loaded?\n', calls);
	failures++;
}

printf(failures ? '%d failed\n' : 'all passed\n', failures);
exit(failures ? 1 : 0);
