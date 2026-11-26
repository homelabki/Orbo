// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// fleet (#79): pure helpers for router/ucode/orbo-fleet.uc, unit-tested on the host.
//
// The list of other Orbo routers this one shows on its Routers screen: an id, a name and an
// address each, nothing secret. The browser signs into each router itself (that router's own
// /ubus); no password or session is ever stored here.
//
// File format (/etc/orbo/fleet.json): { "next": 3, "routers": [ { id, name, address, added } ] }.
// Addresses: an IPv4 address, an IPv6 address in brackets or a host name, each with an optional
// `:port`. They are stored in a canonical form (lower case) so a duplicate is caught.

'use strict';

const MAX_ROUTERS = 32;
const MAX_NAME = 64;
const MAX_ADDRESS = 261;

const IPV4 = /^(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}$/;
const LABEL = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;
const ID = /^r[0-9]{1,6}$/;

/** A port 1-65535 from its decimal text, or null. */
function port_of(v) {
	if (!match(v, /^[0-9]{1,5}$/))
		return null;

	const n = int(v);

	return n >= 1 && n <= 65535 ? n : null;
}

/** True for an IPv6 address (without brackets): hex groups, one `::` at most, an IPv4 tail allowed. */
function is_ipv6(s) {
	if (length(s) < 2 || length(s) > 45 || !match(s, /^[0-9a-f:.]+$/))
		return false;

	const halves = split(s, '::');

	if (length(halves) > 2)
		return false;

	let groups = 0;

	for (let i, h in halves) {
		if (h == '')
			continue;

		const parts = split(h, ':');

		for (let j, p in parts) {
			const last = i == length(halves) - 1 && j == length(parts) - 1;

			if (last && index(p, '.') >= 0) {
				if (!match(p, IPV4))
					return false;

				groups += 2;
			}
			else if (match(p, /^[0-9a-f]{1,4}$/))
				groups++;
			else
				return false;
		}
	}

	return length(halves) == 2 ? groups <= 7 : groups == 8;
}

function is_hostname(s) {
	if (length(s) > 253 || match(s, /^[0-9.]+$/))
		return false;

	for (let l in split(s, '.'))
		if (!match(l, LABEL))
			return false;

	return true;
}

/**
 * Parses an address. Returns `{ address, host, port }` (address canonical: lower case, the port
 * kept when given) or `{ error }` with `required`, `too-long` or `bad-value`.
 */
function parse_address(v) {
	if (v == null || (type(v) == 'string' && trim(v) == ''))
		return { error: 'required' };

	if (type(v) != 'string')
		return { error: 'bad-value' };

	const s = lc(trim(v));

	if (length(s) > MAX_ADDRESS)
		return { error: 'too-long' };

	let host = s, port = null;
	const m6 = match(s, /^\[([^\]]*)\](:([0-9]+))?$/);

	if (m6) {
		if (!is_ipv6(m6[1]))
			return { error: 'bad-value' };

		host = `[${m6[1]}]`;
		port = m6[3];
	}
	else {
		const parts = split(s, ':');

		if (length(parts) > 2)
			return { error: 'bad-value' };

		host = parts[0];
		port = parts[1];

		if (!match(host, IPV4) && !is_hostname(host))
			return { error: 'bad-value' };
	}

	let n = null;

	if (port != null) {
		n = port_of(port);

		if (n == null)
			return { error: 'bad-value' };
	}

	return { address: n == null ? host : `${host}:${n}`, host, port: n };
}

/** Null when the name is fine (empty clears it), else `too-long` or `bad-value`. */
function check_name(name) {
	if (name == null || name == '')
		return null;

	if (type(name) != 'string')
		return 'bad-value';

	if (length(name) > MAX_NAME)
		return 'too-long';

	for (let i = 0; i < length(name); i++) {
		const b = ord(name, i);

		if (b < 32 || b == 127)
			return 'bad-value';
	}

	return null;
}

/** The stored list from the file's text: bad entries dropped, `next` above every id. */
function load(text) {
	let d = null;

	try {
		d = json(text ?? 'null');
	}
	catch (e) {
		d = null;
	}

	const routers = [];
	const seen = {};
	let next = type(d?.next) == 'int' && d.next > 0 ? d.next : 1;

	for (let r in (type(d?.routers) == 'array' ? d.routers : [])) {
		if (type(r) != 'object' || type(r.id) != 'string' || !match(r.id, ID) || seen[r.id])
			continue;

		const a = parse_address(r.address);

		if (a.error || length(filter(routers, (x) => x.address == a.address)))
			continue;

		if (length(routers) >= MAX_ROUTERS)
			break;

		seen[r.id] = true;
		push(routers, {
			id: r.id,
			name: check_name(r.name) || type(r.name) != 'string' ? '' : trim(r.name),
			address: a.address,
			added: type(r.added) == 'int' ? r.added : 0,
		});

		const n = int(substr(r.id, 1));

		if (n >= next)
			next = n + 1;
	}

	return { next, routers };
}

/** The file's text for a list. */
function dump(st) {
	return sprintf('%J', { next: st.next, routers: st.routers });
}

function find(st, id) {
	for (let i, r in st.routers)
		if (r.id == id)
			return i;

	return -1;
}

/** `{ router }` (the list in `st` updated) or `{ error: { kind, message, fields } }`. */
function add(st, args, now) {
	const a = parse_address(args?.address);

	if (a.error)
		return { error: { kind: 'invalid', message: 'invalid address', fields: { address: a.error } } };

	const bad = check_name(args?.name);

	if (bad)
		return { error: { kind: 'invalid', message: 'invalid name', fields: { name: bad } } };

	if (length(filter(st.routers, (r) => r.address == a.address)))
		return { error: { kind: 'invalid', message: `${a.address} is already in the list`, fields: { address: 'exists' } } };

	if (length(st.routers) >= MAX_ROUTERS)
		return { error: { kind: 'invalid', message: `at most ${MAX_ROUTERS} routers`, fields: { address: 'too-many' } } };

	const router = { id: `r${st.next}`, name: trim(args?.name ?? ''), address: a.address, added: now ?? 0 };

	st.next++;
	push(st.routers, router);

	return { router };
}

function need_id(st, id) {
	if (id == null || id == '')
		return { error: { kind: 'invalid', message: 'id is required', fields: { id: 'required' } } };

	const i = type(id) == 'string' ? find(st, id) : -1;

	if (i < 0)
		return { error: { kind: 'not-found', message: `router ${id} not found`, fields: { id: 'not-found' } } };

	return { index: i };
}

/** `{ router }` or `{ error }`. An empty name clears it (the UI then shows the address). */
function rename(st, id, name) {
	const f = need_id(st, id);

	if (f.error)
		return f;

	const bad = check_name(name);

	if (bad)
		return { error: { kind: 'invalid', message: 'invalid name', fields: { name: bad } } };

	st.routers[f.index].name = trim(name ?? '');

	return { router: st.routers[f.index] };
}

/** `{ router }` (the one removed) or `{ error }`. */
function remove(st, id) {
	const f = need_id(st, id);

	if (f.error)
		return f;

	const router = st.routers[f.index];

	splice(st.routers, f.index, 1);

	return { router };
}

export { MAX_ROUTERS, MAX_NAME, parse_address, is_ipv6, check_name, load, dump, add, rename, remove };
