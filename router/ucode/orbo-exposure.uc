// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.exposure` (#396, docs/api.md › orbo.exposure).
//
// The "What's open" screen reads UCI, UPnP and the VPNs through their own methods. This plugin adds what
// they cannot tell: whether fw4's rules are loaded in the kernel at all, and which firewall files of
// the user (nftables snippets, includes) hold rules that Orbo does not read. Read only, no request to
// anything outside the router.

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import { files } from 'orbo.files';
import * as R from 'orbo.rpc';

const F = files(fs);
const guard = R.guard('orbo.exposure');

const USER_DIR = '/etc/nftables.d';
const PKG_DIR = '/usr/share/nftables.d';
const MAX_FILES = 20;

/** Files whose rules Orbo knows: its own tables, and miniupnpd's chains (orbo.upnp lists the ports). */
const KNOWN = /(^|\/)[0-9]*-?(orbo-[a-z]+|miniupnpd)\.nft$|\/miniupnpd\//;

/** `on`: fw4's table is loaded; `off`: it is not; `unknown`: nft did not answer. */
function firewall() {
	// The marker tells "no such table" from "nft failed" without relying on the exit status.
	const out = F.run('nft list tables inet 2>/dev/null && echo done')[0] ?? '';

	if (match(out, /(^|\n)table inet fw4(\n|$)/))
		return 'on';

	return match(out, /(^|\n)done(\n|$)/) ? 'off' : 'unknown';
}

/** The file holds something else than comments (OpenWrt ships examples that are all comments). */
const has_rules = (path) => trim(replace(fs.readfile(path) ?? '', /#[^\n]*/g, '')) != '';

function custom() {
	const out = [];

	const add = (path) => {
		if (length(out) < MAX_FILES && !(path in out) && !match(path, KNOWN) && has_rules(path))
			push(out, path);
	};

	function dir(path, depth) {
		for (let name in sort(fs.lsdir(path) ?? [])) {
			if (match(name, /\.nft$/))
				add(`${path}/${name}`);
			else if (depth > 0)
				dir(`${path}/${name}`, depth - 1);
		}
	}

	dir(USER_DIR, 0);
	dir(PKG_DIR, 2);

	cursor().foreach('firewall', 'include', (s) => {
		if (type(s.path) == 'string' && !(s.enabled in ['0', 'off', 'false', 'no']))
			add(s.path);
	});

	return out;
}

return {
	'orbo.exposure': {
		status: { args: {}, call: guard(() => ({ firewall: firewall(), custom: custom() })) },
	},
};
