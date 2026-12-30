// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives the rpcd plugin router/ucode/orbo-exposure.uc (#396): fw4 loaded or not, and the firewall
// files that hold rules Orbo does not read.

'use strict';

import { test, eq, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

function router(nft) {
	return {
		files: {}, listings: {}, uciconf: { firewall: {} },
		popen: () => ({ out: nft, rc: 0 }),
	};
}

global.FAKE = router('');
const api = loadfile(sourcepath(0, true) + '/../../ucode/orbo-exposure.uc')()['orbo.exposure'];
const status = () => api.status.call({ args: {}, reply: () => die('error reply') });

test('firewall state', () => {
	global.FAKE = router('table inet fw4\ntable inet orbo_parental\ndone\n');
	eq(status(), { firewall: 'on', custom: [] });

	global.FAKE = router('table inet orbo_parental\ndone\n');
	eq(status().firewall, 'off');

	// another table whose name only starts the same
	global.FAKE = router('table inet fw4_old\ndone\n');
	eq(status().firewall, 'off');

	global.FAKE = router('done\n');
	eq(status().firewall, 'off');

	// nft missing or refused: never "off", never "on"
	global.FAKE = router('');
	eq(status().firewall, 'unknown');
});

test('firewall files', () => {
	const F = global.FAKE = router('table inet fw4\ndone\n');
	const S = '/usr/share/nftables.d';

	F.listings['/etc/nftables.d'] = ['README', '10-custom-filter-chains.nft', '20-mine.nft'];
	F.files['/etc/nftables.d/10-custom-filter-chains.nft'] = '## an example\n# chain user_pre_input {\n# }\n\n';
	F.files['/etc/nftables.d/20-mine.nft'] = '# mine\nchain x { }\n';
	F.files['/etc/nftables.d/README'] = 'text';
	F.listings[S] = ['ruleset-post', 'chain-post'];
	F.listings[`${S}/ruleset-post`] = ['90-orbo-parental.nft'];
	F.listings[`${S}/chain-post`] = ['forward', 'input_wan'];
	F.listings[`${S}/chain-post/forward`] = ['20-miniupnpd.nft'];
	F.listings[`${S}/chain-post/input_wan`] = ['x.nft'];
	F.files[`${S}/ruleset-post/90-orbo-parental.nft`] = 'table inet orbo_parental { }';
	F.files[`${S}/chain-post/forward/20-miniupnpd.nft`] = 'jump upnp_forward';
	F.files[`${S}/chain-post/input_wan/x.nft`] = 'tcp dport 22 accept';
	F.files['/etc/firewall.user'] = '# This file is interpreted as shell script.\n';
	F.files['/root/fw.sh'] = 'nft add rule …';
	F.files['/root/off.sh'] = 'nft add rule …';
	F.files['/usr/share/miniupnpd/firewall.include'] = 'exit 0';
	F.uciconf.firewall = {
		a: { '.type': 'include', path: '/etc/firewall.user' },
		b: { '.type': 'include', path: '/root/fw.sh' },
		c: { '.type': 'include', path: '/root/off.sh', enabled: '0' },
		d: { '.type': 'include', path: '/root/gone.sh' },
		e: { '.type': 'include', path: '/usr/share/miniupnpd/firewall.include' },
		f: { '.type': 'include' },
	};

	eq(status().custom, ['/etc/nftables.d/20-mine.nft', `${S}/chain-post/input_wan/x.nft`, '/root/fw.sh']);
});

done();
