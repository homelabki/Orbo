// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// What the provider profiles (#425, 'orbo.providers') need from the router: random bytes for Orange's login and
// the kernel's egress hook. Shared by the orbo.wan and orbo.wizard plugins.
// Installed as /usr/share/ucode/orbo/orangeio.uc, imported as 'orbo.orangeio'.

'use strict';

import * as O from 'orbo.orange';

/** Does this kernel run nftables rules on what a device sends? OpenWrt's own images do. */
function egress_ok(fs) {
	const p = fs.popen('nft -c -f - >/dev/null 2>&1', 'w');

	if (!p)
		return false;

	p.write(O.NFT_PROBE);
	return p.close() == 0;
}

/**
 * A copy of a valid `WizardUplink`, ready for orbo.wan uplink_ops: with a new password, the authentication
 * value made from it. One sent by the caller is never used.
 */
function prepare(fs, u) {
	if (u.proto != 'dhcp' || type(u.orange) != 'object')
		return u;

	const orange = { username: u.orange.username, macaddr: u.orange.macaddr };

	if (length(u.orange.password ?? '')) {
		const f = fs.open('/dev/urandom', 'r'), random = f?.read(17);

		f?.close();

		if (length(random) != 17)
			die('no random bytes');

		orange.auth = O.auth_value(u.orange.username, u.orange.password, random);
	}

	return { ...u, orange };
}

export { egress_ok, prepare };
