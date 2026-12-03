// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives router/ucode/orbo-events.uc against the fakes: `list` reads logd and, for mwan3 lines,
// the uplinks right now (netifd's dump, uci) to apply the single-Internet rule (#217).

'use strict';

import { test, eq, done } from 't';
import { make } from 'fakerpcd';

global.UBUS_STATUS_INVALID_ARGUMENT = 2;
global.UBUS_STATUS_UNKNOWN_ERROR = 9;

const LINE = (id, msg) => ({ msg, id, priority: 4, source: 0, time: 1796322314000 + id });

function router(network, up) {
	const F = make();

	F.uciconf = { network, mwan3: {}, orbo: {} };
	F.call = (o, m, a) => {
		if (o == 'log' && m == 'read')
			return { log: [
				LINE(1, 'mwan3track[1]: Interface wan (eth1) is offline'),
				LINE(2, 'mwan3track[1]: Interface wwan (phy0-sta0) is online'),
			] };

		if (o == 'network.interface' && m == 'dump')
			return { interface: map(keys(up), (k) => ({ interface: k, up: up[k] })) };

		return null;
	};

	return F;
}

const iface = (name, extra) => ({ '.type': 'interface', '.name': name, proto: 'dhcp', ...(extra ?? {}) });

function list(F) {
	global.FAKE = F;

	const api = loadfile(sourcepath(0, true) + '/../../ucode/orbo-events.uc')()['orbo.events'];
	let out = null;
	const r = api.list.call({ args: { type: ['wan-failover'] }, reply: (d, c) => { out = [c, d]; } });

	return out ?? [0, r];
}

test('list: one uplink → mwan3 offline says the Internet was lost', () => {
	const out = list(router({ wan: iface('wan') }, { wan: false })), code = out[0], r = out[1];

	eq(code, 0);
	eq(map(r.events, (e) => e.key), ['events.wan.online', 'events.wan.lost']);
});

test('list: the Wi-Fi uplink is the Internet → the wired WAN offline line is dropped', () => {
	const out = list(router({ wan: iface('wan'), wwan: iface('wwan') }, { wan: false, wwan: true })), code = out[0], r = out[1];

	eq(code, 0);
	eq(map(r.events, (e) => [e.iface, e.key]), [['wwan', 'events.wan.online']]);
});

done();
