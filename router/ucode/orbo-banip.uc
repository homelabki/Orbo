// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.banip` (#364, docs/api.md › orbo.banip): banIP (optional package,
// feature `banip`) drops connections from and to addresses on public lists.
// - status: installed, on, what banIP is doing, the lists with their counters, the allow list;
// - setEnabled, setLists: write banip.global, then the helper starts or stops banIP;
// - addAllow, removeAllow: the user's entries in /etc/banip/banip.allowlist;
// - update: download the lists again.
// Not staged through safe apply: banIP filters only what comes from or goes to the Internet (its rules
// accept everything else first), so the local network always reaches the router, and the list
// downloads could not run inside the 60 s of an apply.
// banIP's scripts ask rpcd (`rpc-sys packagelist`), which is this process: they are never run from
// here, only by the detached helper /usr/libexec/orbo-banip.

'use strict';

import * as fs from 'fs';
import { cursor } from 'uci';
import * as B from 'orbo.banip';
import * as R from 'orbo.rpc';
import { files } from 'orbo.files';

const F = files(fs);
const fail = R.fail;
const guard = R.guard('orbo.banip');

const installed = () => !!fs.access(B.INIT);
const state = () => B.read_state({ readfile: fs.readfile, access: fs.access, lsdir: fs.lsdir, run: F.run }, cursor(), time());

const feeds = () => B.parse_feeds(fs.readfile(B.CUSTOM_FEEDS), fs.readfile(B.FEEDS));

const meminfo = () => B.meminfo(fs.readfile('/proc/meminfo'));

function status() {
	if (!installed())
		return { installed: false, enabled: false, state: 'off', custom: false, lists: [], allow: [], automatic: [], blocked: 0 };

	const s = state();
	const allow = B.parse_allow(fs.readfile(B.ALLOWLIST));
	const lists = B.lists_view(feeds(), s.selected, s.table);
	const out = {
		installed: true,
		enabled: s.enabled,
		...B.state_of(s),
		// Settings made in LuCI: Orbo changes the lists and the allow list only.
		custom: s.global[B.MANAGED] != '1' && !B.untouched(s.global),
		lists,
		blocked: 0,
		allow: map(filter(allow, (e) => !e.auto), (e) => {
			const a = { address: e.address, kind: e.kind };

			if (e.name)
				a.name = e.name;

			return a;
		}),
		memory: { ...meminfo(), base: B.MEM_BASE },
		automatic: map(filter(allow, (e) => e.auto), (e) => e.address),
	};

	for (let id, c in s.table?.lists ?? {})
		if (id != 'allowlist')
			out.blocked += c.inbound + c.outbound;

	if (out.state == 'active') {
		const n = B.element_count(s.runtime.element_count), at = fs.stat(B.RUNTIME)?.mtime;

		if (n != null)
			out.entries = n;

		if (at)
			out.loaded_at = at;
	}

	return out;
}

/** Starts the helper detached; `loading` until it is done. */
function helper(verb) {
	fs.mkdir('/var/run/orbo', 0700);
	fs.mkdir(B.DIR, 0700);

	const f = fs.open(`${B.DIR}/pending`, 'w', 0600);

	f?.write(`${time()}`);
	f?.close();
	system(`${B.HELPER} ${verb} </dev/null >/dev/null 2>&1 &`);
}

function no_banip(req) {
	return fail(req, 'not-found', 'banIP is not installed', { package: 'not-found' });
}

/** Refuses `lists` that do not fit in memory: true when refused. */
function memory_refused(req, lists, s) {
	const m = B.memory(meminfo(), lists, B.loaded_lists(s.table));

	if (!m.issue)
		return false;

	fail(req, 'invalid', `not enough memory: ${m.needed} MB needed, ${m.available} MB available of ${m.total} MB`,
		{ memory: m.issue }, { needed: m.needed, available: m.available, total: m.total });

	return true;
}

/** Writes options of banip.global (an empty list deletes one) and commits. */
function write(options) {
	const c = cursor();

	if (c.get('banip', 'global') == null)
		c.set('banip', 'global', 'banip');

	for (let k, v in options)
		if (type(v) == 'array' && !length(v))
			c.delete('banip', 'global', k);
		else
			c.set('banip', 'global', k, v);

	return c.commit('banip');
}

function m_status(req) {
	return status();
}

function m_set_enabled(req, args) {
	if (type(args.enabled) != 'bool')
		return fail(req, 'invalid', 'enabled must be true or false', { enabled: 'required' });

	if (!installed())
		return no_banip(req);

	const s = state(), options = { ban_enabled: args.enabled ? '1' : '0' };

	if (args.enabled) {
		const lists = args.lists ?? s.selected;
		const issue = B.lists_issue(lists, feeds(), s.selected);

		if (issue)
			return fail(req, 'invalid', 'choose at least one known list', { lists: issue });

		if (memory_refused(req, lists, s))
			return null;

		// First time, and nothing set in LuCI: Orbo's settings. Never over the user's.
		if (B.untouched(s.global)) {
			for (let k, v in B.DEFAULTS)
				options[k] = v;

			options[B.MANAGED] = '1';
		}

		options.ban_feed = B.merge_lists(s.selected, lists);
	}

	if (!write(options))
		return fail(req, 'unknown', 'cannot save /etc/config/banip');

	helper('apply');

	// Before the helper made the boot link.
	return { ...status(), enabled: args.enabled, state: args.enabled ? 'loading' : 'off' };
}

function m_set_lists(req, args) {
	if (!installed())
		return no_banip(req);

	const s = state();
	const issue = B.lists_issue(args.lists, feeds(), s.selected);

	if (issue)
		return fail(req, 'invalid', 'choose at least one known list', { lists: issue });

	const added = filter(args.lists, (l) => index(s.selected, l) < 0);

	if (s.enabled && length(added) && memory_refused(req, args.lists, s))
		return null;

	if (!write({ ban_feed: B.merge_lists(s.selected, args.lists) }))
		return fail(req, 'unknown', 'cannot save /etc/config/banip');

	if (s.enabled)
		helper('apply');

	return status();
}

/** Writes the allow list (tmp + rename, 0644 like the package's). */
function save_allow(text) {
	const tmp = `${B.ALLOWLIST}.orbo-tmp`;
	const f = fs.open(tmp, 'w', 0644);

	if (!f)
		return false;

	f.write(text);
	f.close();

	return fs.rename(tmp, B.ALLOWLIST);
}

function m_add_allow(req, args) {
	const issue = B.address_issue(args.address);

	if (issue)
		return fail(req, 'invalid', 'an IPv4 or IPv6 address, or a network such as 203.0.113.0/24', { address: issue });

	if (!installed())
		return no_banip(req);

	const address = B.canonical(args.address), text = fs.readfile(B.ALLOWLIST);

	if (B.has_entry(text, address))
		return fail(req, 'invalid', `${address} is already in the allow list`, { address: 'exists' });

	if (length(filter(B.parse_allow(text), (e) => !e.auto)) >= B.MAX_ALLOW)
		return fail(req, 'invalid', `at most ${B.MAX_ALLOW} entries`, { address: 'too-many' });

	if (!save_allow(B.with_entry(text, address, args.name)))
		return fail(req, 'unknown', `cannot write ${B.ALLOWLIST}`);

	// In force at once; banIP reads the file again when it starts.
	const s = state();

	if (s.enabled && (s.busy || F.run(`nft add element inet banIP allowlist.${B.is_v6(address) ? 'v6' : 'v4'} '{ ${address} }' 2>&1`)[1] != 0))
		helper('apply');

	return status();
}

function m_remove_allow(req, args) {
	if (type(args.address) != 'string' || args.address == '')
		return fail(req, 'invalid', 'address is required', { address: 'required' });

	if (!installed())
		return no_banip(req);

	const text = B.without_entry(fs.readfile(B.ALLOWLIST), args.address);

	if (text == null)
		return fail(req, 'not-found', `${args.address} is not in the allow list`, { address: 'not-found' });

	if (!save_allow(text))
		return fail(req, 'unknown', `cannot write ${B.ALLOWLIST}`);

	// Not `nft delete element`: it could cut a hole in a range that stays allowed.
	if (state().enabled)
		helper('apply');

	return status();
}

function m_update(req) {
	if (!installed())
		return no_banip(req);

	const s = state();

	if (!s.enabled)
		return fail(req, 'conflict', 'banIP is off');

	if (!s.busy)
		helper('refresh');

	return status();
}

return {
	'orbo.banip': {
		status: { args: {}, call: guard(m_status) },
		setEnabled: { args: { enabled: false, lists: [] }, call: guard(m_set_enabled) },
		setLists: { args: { lists: [] }, call: guard(m_set_lists) },
		addAllow: { args: { address: '', name: '' }, call: guard(m_add_allow) },
		removeAllow: { args: { address: '' }, call: guard(m_remove_allow) },
		update: { args: {}, call: guard(m_update) },
	},
};
