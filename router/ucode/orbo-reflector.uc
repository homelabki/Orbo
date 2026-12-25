// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.reflector` (#362, docs/api.md › orbo.reflector).
//
// Read only: whether avahi is installed, the reflector is on (committed config) and running, and the
// networks it reflects between. Turning it on or off is UCI (`orbo.mdns` and its firewall sections),
// staged by the UI through orbo.apply; /etc/init.d/orbo-reflector follows it.

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as F from 'orbo.reflector';
import { proc } from 'orbo.proc';
import * as R from 'orbo.rpc';

const P = proc(fs);
const guard = R.guard('orbo.reflector');

function m_status(req) {
	const c = cursor(), cfg = {};

	for (let n in ['orbo', 'network', 'firewall'])
		cfg[n] = c.get_all(n) ?? {};

	const installed = !!fs.access(F.DAEMON), on = F.enabled(cfg);

	return {
		installed,
		enabled: on,
		running: installed && on && !!fs.access(F.CONF) && P.find_exe(P.real(F.DAEMON)) != null,
		// A network whose device only netifd knows is listed too: its name stands in for the device.
		networks: on ? map(F.networks(cfg, (n) => n), (n) => n.name) : [],
	};
}

return {
	'orbo.reflector': {
		status: { args: {}, call: guard(m_status) },
	},
};
