// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of the safe-apply engine (rpcd plugin router/ucode/orbo-apply.uc):
// op validation, `uci changes` parsing, health-check evaluation and state transitions.
// No I/O and no native modules, so router/tests/unit/ can run it with a plain ucode build.
// Installed as /usr/share/ucode/orbo/safeapply.uc, imported as 'orbo.safeapply'.

'use strict';

// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 (85922056) fails to
// parse `export function` declarations in modules.

/** UCI configs the engine may stage. Keep equal to the `uci` write scope of router/acl/orbo.json. */
// dns (#56): https-dns-proxy (DNS-over-HTTPS instances); orbo_parental: parental (#58); sqm: QoS (#60).
const CONFIGS = ['ddns', 'dhcp', 'firewall', 'https-dns-proxy', 'mwan3', 'network', 'orbo', 'system', 'wireless', 'orbo_parental', 'sqm', /* upnp (#51) */ 'upnpd', /* storage (#77) */ 'ksmbd', 'minidlna', /* poe (#402) */ 'poe'];

const CHECKS = ['wan', 'lan', 'ui', 'dns'];

const TIMEOUT_DEFAULT = 60;
const TIMEOUT_MIN = 30;
const TIMEOUT_MAX = 300;

const MAX_OPS = 200;
const MAX_LABEL = 120;

/** Seconds after apply during which a failing check is reported `pending`, not `fail`. */
const GRACE = { wan: 30, lan: 20, ui: 15, dns: 20 };

/** Seconds after apply before any check may report `ok` (services are still reloading). */
const SETTLE = 5;

/** Label sets kept in the state file (one per session that staged something). */
const MAX_LABEL_SESSIONS = 8;

const NAME = /^[A-Za-z0-9_]+$/;

// vpn (#54): option values `diff` replaces with REDACTED.
// storage (#170): `password_hash`, the NT hash of an SMB user's password.
// Orange (#425): `secretopts` holds the line's authentication value (`sendopts` in one set up by hand).
const SECRET_OPTIONS = ['private_key', 'preshared_key', 'password_hash', 'sendopts', 'secretopts'];
const REDACTED = '(hidden)';
const TYPE = /^[A-Za-z0-9_-]+$/;

function is_name(s) {
	return type(s) == 'string' && match(s, NAME) != null;
}

function is_value(v) {
	if (type(v) == 'string')
		return true;

	if (type(v) != 'array')
		return false;

	for (let x in v)
		if (type(x) != 'string')
			return false;

	return true;
}

function check_config(f, p, config) {
	if (type(config) != 'string' || !length(config))
		f[p + 'config'] = 'required';
	else if (match(config, TYPE) == null)	// config names may contain '-' (https-dns-proxy)
		f[p + 'config'] = 'bad-name';
	else if (!(config in CONFIGS))
		f[p + 'config'] = 'not-allowed';
}

function check_section(f, p, section) {
	if (type(section) != 'string' || !length(section))
		f[p + 'section'] = 'required';
	else if (!is_name(section))
		f[p + 'section'] = 'bad-name';
}

function check_values(f, p, values, required) {
	if (values == null && !required)
		return;

	if (type(values) != 'object' || !length(values)) {
		f[p + 'values'] = 'required';
		return;
	}

	for (let k, v in values) {
		if (!is_name(k))
			f[p + 'values.' + k] = 'bad-name';
		else if (!is_value(v))
			f[p + 'values.' + k] = 'bad-value';
	}
}

function check_names(f, key, list) {
	if (type(list) != 'array' || !length(list)) {
		f[key] = 'required';
		return;
	}

	for (let i = 0; i < length(list); i++)
		if (!is_name(list[i]))
			f[key + '.' + i] = 'bad-name';
}

/**
 * Shape validation of a `stage` call. Returns null when valid, else
 * `{ "ops.<i>.<field>": "<reason>" }` (reasons are i18n key suffixes).
 */
function validate_ops(ops, label) {
	const f = {};

	if (label != null && (type(label) != 'string' || length(label) > MAX_LABEL))
		f.label = type(label) == 'string' ? 'too-long' : 'bad-value';

	if (type(ops) != 'array' || !length(ops))
		f.ops = 'required';
	else if (length(ops) > MAX_OPS)
		f.ops = 'too-many';
	else
		for (let i = 0; i < length(ops); i++) {
			const op = ops[i], p = `ops.${i}.`;

			if (type(op) != 'object') {
				f[`ops.${i}`] = 'bad-value';
				continue;
			}

			check_config(f, p, op.config);

			switch (op.op) {
			case 'set':
				check_section(f, p, op.section);
				check_values(f, p, op.values, true);
				break;

			case 'add':
				if (type(op.type) != 'string' || !length(op.type))
					f[p + 'type'] = 'required';
				else if (match(op.type, TYPE) == null)
					f[p + 'type'] = 'bad-name';

				if (op.name != null && !is_name(op.name))
					f[p + 'name'] = 'bad-name';

				check_values(f, p, op.values, false);
				break;

			case 'delete':
				check_section(f, p, op.section);

				if (op.options != null)
					check_names(f, p + 'options', op.options);

				break;

			case 'order':
				check_names(f, p + 'sections', op.sections);
				break;

			default:
				f[p + 'op'] = 'unknown-op';
			}
		}

	return length(f) ? f : null;
}

/** Distinct configs touched by a list of (valid) ops, in first-use order. */
function configs_of(ops) {
	const out = [];

	for (let op in ops)
		if (!(op.config in out))
			push(out, op.config);

	return out;
}

/** Index of the first op that touches `config`. */
function first_op_with(ops, config) {
	for (let i = 0; i < length(ops); i++)
		if (ops[i].config == config)
			return i;

	return 0;
}

/**
 * Checks the ops against the sections that exist (committed + already staged in this session).
 * `existing` maps config -> array of section names. Ops are replayed in order, so a named `add`
 * can be targeted by a later op of the same change set. Returns null or fields like validate_ops.
 */
function validate_against(ops, existing) {
	const f = {}, have = {};
	// wwan band (#286): only on a router with a wireless config of its own (a VM without radios stages
	// a Wi-Fi uplink into an empty one).
	const radios = length(existing?.wireless ?? []) > 0;

	for (let c, names in existing) {
		have[c] = {};

		for (let n in names)
			have[c][n] = true;
	}

	for (let i = 0; i < length(ops); i++) {
		const op = ops[i], p = `ops.${i}.`, sections = have[op.config] ??= {};

		// wwan band (#286): a wireless `device` must name a radio section that exists.
		if (radios && op.config == 'wireless' && op.op in ['set', 'add'] && type(op.values?.device) == 'string' &&
		    length(op.values.device) && !sections[op.values.device])
			f[p + 'values.device'] = 'not-found';

		switch (op.op) {
		case 'set':
			if (!sections[op.section])
				f[p + 'section'] = 'not-found';

			break;

		case 'add':
			if (op.name != null) {
				if (sections[op.name])
					f[p + 'name'] = 'exists';

				sections[op.name] = true;
			}

			break;

		case 'delete':
			if (!sections[op.section])
				f[p + 'section'] = 'not-found';
			else if (op.options == null)
				delete sections[op.section];

			break;

		case 'order':
			for (let j = 0; j < length(op.sections); j++)
				if (!sections[op.sections[j]])
					f[p + 'sections.' + j] = 'not-found';

			break;
		}
	}

	return length(f) ? f : null;
}

/** rpcd `uci` call for one op: [method, args]. */
function op_call(op, sid) {
	const a = { config: op.config, ubus_rpc_session: sid };

	switch (op.op) {
	case 'set':
		a.section = op.section;
		a.values = op.values;
		return ['set', a];

	case 'add':
		a.type = op.type;

		if (op.name != null)
			a.name = op.name;

		if (op.values != null)
			a.values = op.values;

		return ['add', a];

	case 'delete':
		a.section = op.section;

		if (op.options != null)
			a.options = op.options;

		return ['delete', a];

	case 'order':
		a.sections = op.sections;
		return ['order', a];
	}

	return null;
}

/** Key under which an op's label is stored: "config.section" (or "config" for order). */
function label_key(op, added_section) {
	switch (op.op) {
	case 'add':
		return added_section ? `${op.config}.${added_section}` : null;

	case 'order':
		return op.config;

	default:
		return `${op.config}.${op.section}`;
	}
}

/* ── idempotent staging (#245) ───────────────────────────────────────── */

// Staging is idempotent per option: the plugin reads the session's pending changes, folds this
// call's ops into them, reverts the touched configs and replays only the net difference from the
// committed values. So on → off → on leaves one pending change, and back to the committed value
// leaves none. rpcd keeps the session delta in a private random directory and only reverts whole
// configs, so the net state is computed here and replayed through rpcd's own `uci` calls.

/** UCI value as rpcd stores it: '' and [] delete the option (null). */
function norm(v) {
	if (v == null || v == '' || (type(v) == 'array' && !length(v)))
		return null;

	return v;
}

function same_value(a, b) {
	a = norm(a);
	b = norm(b);

	if (type(a) == 'array' && type(b) == 'array') {
		if (length(a) != length(b))
			return false;

		for (let i = 0; i < length(a); i++)
			if (`${a[i]}` != `${b[i]}`)
				return false;

		return true;
	}

	if (type(a) == 'array' || type(b) == 'array')
		return false;

	return a == null ? b == null : (b != null && `${a}` == `${b}`);
}

/** A config as { order: [name], secs: { name: { type, anon, added, values } } } from rpcd `uci get` values. */
function sim_of(values) {
	const names = sort(keys(values ?? {}), (a, b) => (values[a]?.['.index'] ?? 0) - (values[b]?.['.index'] ?? 0));
	const c = { order: names, secs: {} };

	for (let n in names) {
		const s = values[n], v = {};

		for (let k, x in s)
			if (substr(k, 0, 1) != '.' && norm(x) != null)
				v[k] = x;

		c.secs[n] = { type: s?.['.type'], anon: !!s?.['.anonymous'], added: false, values: v };
	}

	return c;
}

function sim_drop(c, name) {
	delete c.secs[name];

	const i = index(c.order, name);

	if (i >= 0)
		splice(c.order, i, 1);
}

function sim_new(c, name, type_, anon) {
	if (c.secs[name] != null)
		sim_drop(c, name);

	c.secs[name] = { type: type_, anon, added: true, values: {} };
	push(c.order, name);
}

/** libuci uci_reorder_section: the section moves to position pos. */
function sim_move(c, name, pos) {
	const i = index(c.order, name);

	if (i < 0)
		return;

	splice(c.order, i, 1);
	splice(c.order, min(max(+pos || 0, 0), length(c.order)), 0, name);
}

function as_list(v) {
	return type(v) == 'array' ? [...v] : v == null ? [] : [v];
}

/** Replays one rpcd `uci changes` entry ([op, section, option?, value?]) on a config. */
function sim_entry(c, e) {
	const op = e[0], name = e[1], sec = c.secs[name];

	switch (op) {
	case 'add':
		sim_new(c, name, e[2], true);
		break;

	case 'set':
		if (length(e) == 3) {
			if (sec == null)
				sim_new(c, name, e[2], false);
			else
				sec.type = e[2];
		}
		else if (sec != null) {
			if (norm(e[3]) == null)
				delete sec.values[e[2]];
			else
				sec.values[e[2]] = e[3];
		}

		break;

	case 'remove':
		if (length(e) == 2)
			sim_drop(c, name);
		else if (sec != null)
			delete sec.values[e[2]];

		break;

	case 'list-add':
		if (sec != null)
			sec.values[e[2]] = [...as_list(sec.values[e[2]]), e[3]];

		break;

	case 'list-del':
		if (sec != null) {
			sec.values[e[2]] = filter(as_list(sec.values[e[2]]), (x) => `${x}` != `${e[3]}`);

			if (!length(sec.values[e[2]]))
				delete sec.values[e[2]];
		}

		break;

	case 'rename':
		if (sec == null)
			break;

		if (length(e) == 3) {
			c.secs[e[2]] = { ...sec, anon: false };
			delete c.secs[name];
			c.order[index(c.order, name)] = e[2];
		}
		else if (e[2] in sec.values) {
			sec.values[e[3]] = sec.values[e[2]];
			delete sec.values[e[2]];
		}

		break;

	case 'order':
		sim_move(c, name, e[2]);
		break;
	}
}

/**
 * The replay that makes a session's pending changes for the configs in `base` equal to its
 * pending entries (`pending`, rpcd `uci changes`) followed by `ops` (validated stage ops).
 * `base` is the session view with nothing pending ({ config: rpcd `uci get` values }).
 * Returns { ops, index }: replay ops in stage-op form, and for each the caller's op index it
 * comes from (null: only earlier pending changes). An anonymous section is added with a `ref`
 * (its old name, or `#<i>` for ops[i]) instead of a name: rpcd picks a new name on replay, and
 * later replay ops use the ref (see resolve_op).
 */
function stage_plan(base, pending, ops) {
	const out = [], index_ = [];
	const touch = {};	// "config.section[.option]" or "config" (order) -> caller op index

	for (let config in keys(base)) {
		const from = sim_of(base[config]), to = sim_of(base[config]);

		for (let e in pending?.[config] ?? [])
			if (type(e) == 'array' && length(e) >= 2)
				sim_entry(to, e);

		for (let i = 0; i < length(ops ?? []); i++) {
			const op = ops[i];

			if (op.config != config)
				continue;

			switch (op.op) {
			case 'set':
				for (let k, v in op.values) {
					sim_entry(to, ['set', op.section, k, v]);
					touch[`${config}.${op.section}.${k}`] = i;
				}

				break;

			case 'delete':
				if (op.options != null)
					for (let k in op.options) {
						sim_entry(to, ['remove', op.section, k]);
						touch[`${config}.${op.section}.${k}`] = i;
					}
				else {
					sim_entry(to, ['remove', op.section]);
					touch[`${config}.${op.section}`] = i;
				}

				break;

			case 'add': {
				const name = op.name ?? `#${i}`;

				sim_new(to, name, op.type, op.name == null);
				touch[`${config}.${name}`] = i;

				for (let k, v in op.values ?? {})
					if (norm(v) != null)
						to.secs[name].values[k] = v;

				break;
			}

			case 'order':
				for (let j = 0; j < length(op.sections); j++)
					sim_move(to, op.sections[j], j);

				touch[config] = i;
				break;
			}
		}

		const emit = (op, keys_) => {
			let at = null;

			for (let k in keys_)
				if (touch[k] != null && (at == null || touch[k] > at))
					at = touch[k];

			push(out, op);
			push(index_, at);
		};

		// A section kept from base: same name and type, not deleted then re-added as something else.
		const kept = (n) => from.secs[n] != null && to.secs[n] != null && to.secs[n].type == from.secs[n].type &&
			to.secs[n].anon == from.secs[n].anon;

		for (let n in from.order)
			if (!kept(n))
				emit({ op: 'delete', config, section: n }, [`${config}.${n}`]);

		const natural = filter(from.order, kept);

		for (let n in to.order) {
			if (kept(n))
				continue;

			const s = to.secs[n], op = { op: 'add', config, type: s.type };

			if (s.anon)
				op.ref = n;
			else
				op.name = n;

			if (length(s.values))
				op.values = { ...s.values };

			emit(op, [`${config}.${n}`, ...map(keys(s.values), (k) => `${config}.${n}.${k}`)]);
			push(natural, n);
		}

		for (let n in from.order) {
			if (!kept(n))
				continue;

			const a = from.secs[n].values, b = to.secs[n].values, values = {}, gone = [];

			for (let k, v in b)
				if (!same_value(a[k], v))
					values[k] = v;

			for (let k in keys(a))
				if (norm(b[k]) == null)
					push(gone, k);

			if (length(values))
				emit({ op: 'set', config, section: n, values }, map(keys(values), (k) => `${config}.${n}.${k}`));

			if (length(gone))
				emit({ op: 'delete', config, section: n, options: gone }, map(gone, (k) => `${config}.${n}.${k}`));
		}

		let moved = false;

		for (let j = 0; j < length(to.order); j++)
			if (to.order[j] != natural[j])
				moved = true;

		if (moved)
			emit({ op: 'order', config, sections: [...to.order] }, [config]);
	}

	return { ops: out, index: index_ };
}

/** A replay op with its section refs swapped for the names rpcd gave on replay (`names`: { "config.ref": name }). */
function resolve_op(op, names) {
	const r = (n) => names?.[`${op.config}.${n}`] ?? n;
	const o = { ...op };

	delete o.ref;

	if (o.section != null)
		o.section = r(o.section);

	if (o.sections != null)
		o.sections = map(o.sections, r);

	return o;
}

/** Moves the session's labels of anonymous sections to the names rpcd gave them on replay. */
function rename_labels(s, sid, names) {
	const mine = s?.labels?.[sid];

	if (mine == null)
		return s;

	const next = {};

	for (let k, v in mine)
		next[names?.[k] != null ? `${split(k, '.', 2)[0]}.${names[k]}` : k] = v;

	s.labels[sid] = next;

	return s;
}

/** Drops the session's labels whose config.section (or config, for order) has no pending change left. */
function prune_labels(s, sid, changes) {
	const mine = s?.labels?.[sid];

	if (mine == null)
		return s;

	for (let k in keys(mine)) {
		const p = split(k, '.', 2);
		const list = changes?.[p[0]] ?? [];
		let used = false;

		for (let c in list)
			if (length(p) == 1 || c?.[1] == p[1])
				used = true;

		if (!used)
			delete mine[k];
	}

	if (!length(mine))
		delete s.labels[sid];

	return s;
}

/**
 * Converts rpcd `uci changes` output (`{ config: [[op, section, option?, value?], ...] }`)
 * into PendingChange objects. A 3-element entry carries an option for `remove`, and a
 * value for section-level `add`/`set`/`rename`/`order`.
 *
 * One line per option (#245): an option's `remove`, `set` and list entries are folded into its
 * final value (`set`, or `remove` when it ends up deleted), at the place of its first entry. List
 * entries on an option whose earlier value is unknown (no set or remove before them) stay as they are.
 */
function parse_changes(changes, labels) {
	const out = [];

	labels ??= {};

	for (let config in sort(keys(changes ?? {}))) {
		const rows = [], folds = {};

		for (let c in changes[config]) {
			if (type(c) != 'array' || length(c) < 2)
				continue;

			const e = { config, op: c[0], section: c[1] };

			if (length(c) >= 4) {
				e.option = c[2];
				e.value = type(c[3]) == 'array' ? c[3] : `${c[3]}`;
			}
			else if (length(c) == 3) {
				if (c[0] == 'remove')
					e.option = c[2];
				else
					e.value = `${c[2]}`;
			}

			if (e.option == null || !(e.op in ['set', 'remove', 'list-add', 'list-del'])) {
				push(rows, e);
				continue;
			}

			const k = `${e.section}.${e.option}`;
			let f = folds[k];

			if (f == null) {
				f = folds[k] = { e: { config, op: 'set', section: e.section, option: e.option }, known: false, value: null, raw: [] };
				push(rows, f);
			}

			switch (e.op) {
			case 'set':
			case 'remove':
				f.known = true;
				f.value = e.op == 'set' ? e.value : null;
				f.raw = [];
				break;

			case 'list-add':
				if (f.known)
					f.value = [...(type(f.value) == 'array' ? f.value : f.value == null ? [] : [f.value]), e.value];
				else
					push(f.raw, e);

				break;

			case 'list-del':
				if (f.known)
					f.value = filter(type(f.value) == 'array' ? f.value : f.value == null ? [] : [f.value], (x) => x != e.value);
				else
					push(f.raw, e);

				break;
			}
		}

		for (let r in rows) {
			let list = [r];

			if (r.e != null) {
				if (!r.known)
					list = r.raw;
				else if (norm(r.value) == null)
					list = [{ ...r.e, op: 'remove' }];
				else
					list = [{ ...r.e, value: r.value }];
			}

			for (let e in list) {
				// vpn (#54): WireGuard private and preshared keys never go back to the UI through diff;
				// storage (#170): nor the NT hash of an SMB user's password.
				if ((config == 'network' || config == 'ksmbd') && e.option in SECRET_OPTIONS && e.value != null)
					e.value = REDACTED;

				const label = labels[`${config}.${e.section}`] ?? labels[config];

				if (label != null)
					e.label = label;

				push(out, e);
			}
		}
	}

	return out;
}

/** Number of pending changes as the review lists them (one per option, see parse_changes). */
function count_changes(changes) {
	return length(parse_changes(changes));
}

/** Validated rollback timeout in seconds, or null when out of range. */
function normalize_timeout(t) {
	if (t == null)
		return TIMEOUT_DEFAULT;

	if (type(t) != 'int' || t < TIMEOUT_MIN || t > TIMEOUT_MAX)
		return null;

	return t;
}

/* ── health checks: observations → { status, detail } ─────────────────── */

function has_default_route(iface) {
	for (let r in iface.route ?? [])
		if (r.mask == 0 && (r.target == '0.0.0.0' || r.target == '::'))
			return true;

	return false;
}

/** `wan`: an up interface carries a default route. `dump` is `network.interface dump`. */
function check_wan(dump) {
	if (type(dump?.interface) != 'array')
		return { status: 'fail', detail: 'unavailable' };

	let wan = null;

	for (let i in dump.interface) {
		if (i.up && has_default_route(i))
			return { status: 'ok' };

		if (match(i.interface, /^wan/) && (!wan || i.up))
			wan = i;
	}

	if (!wan)
		return { status: 'skipped', detail: 'not-configured' };

	return { status: 'fail', detail: wan.up ? 'no-default-route' : 'down' };
}

/** `lan`: interface `lan` is up with an address. */
function check_lan(dump) {
	if (type(dump?.interface) != 'array')
		return { status: 'fail', detail: 'unavailable' };

	for (let i in dump.interface) {
		if (i.interface != 'lan')
			continue;

		if (!i.up)
			return { status: 'fail', detail: 'down' };

		if (!length(i['ipv4-address'] ?? []) && !length(i['ipv6-address'] ?? []))
			return { status: 'fail', detail: 'no-address' };

		return { status: 'ok' };
	}

	return { status: 'skipped', detail: 'not-configured' };
}

/** Port numbers from uhttpd `listen_http`/`listen_https` values ("0.0.0.0:8888", "[::]:8889", "8888"). */
function listen_ports(values) {
	const out = [];

	for (let v in (type(values) == 'array' ? values : [values])) {
		const m = match(`${v ?? ''}`, /([0-9]+)$/);

		if (m && !(+m[1] in out))
			push(out, +m[1]);
	}

	return out;
}

/** Local ports from /proc/net/{tcp,tcp6,udp,udp6}; `state` "0A" = LISTEN (tcp), null = any (udp). */
function proc_net_ports(text, state) {
	const out = [];

	for (let line in split(text ?? '', '\n')) {
		const f = split(trim(line), /[ \t]+/);

		if (length(f) < 4 || f[0] == 'sl')
			continue;

		if (state != null && f[3] != state)
			continue;

		const m = match(f[1], /:([0-9A-Fa-f]+)$/);
		const port = m ? hex(m[1]) : null;

		if (port != null && !(port in out))
			push(out, port);
	}

	return out;
}

function instance_ports(inst) {
	const out = [];
	const cmd = inst?.command ?? [];

	for (let i = 0; i < length(cmd) - 1; i++)
		if (cmd[i] == '-p' || cmd[i] == '-s')
			for (let p in listen_ports(cmd[i + 1]))
				push(out, p);

	return out;
}

/**
 * `ui`: a running uhttpd instance serves Orbo's ports and the kernel has a listening socket on one.
 * `instances`: `service list {name:"uhttpd"}` → uhttpd.instances (procd names them instance1, …).
 * `ports`: Orbo's ports from uci uhttpd.orbo (null when the section does not exist).
 */
function check_ui(instances, ports, listening) {
	if (!length(ports ?? []))
		return { status: 'skipped', detail: 'not-configured' };

	let serving = false;

	for (let name, inst in instances ?? {})
		if (inst?.running)
			for (let p in instance_ports(inst))
				if (p in ports)
					serving = true;

	if (!serving)
		return { status: 'fail', detail: 'not-running' };

	for (let p in ports)
		if (p in (listening ?? []))
			return { status: 'ok' };

	return { status: 'fail', detail: 'not-listening' };
}

/** `dns`: a dnsmasq instance is running and UDP port 53 is bound. Never blocks on a lookup. */
function check_dns(instances, udp) {
	if (!length(instances ?? {}))
		return { status: 'skipped', detail: 'not-configured' };

	let running = false;

	for (let name, inst in instances)
		if (inst?.running)
			running = true;

	if (!running)
		return { status: 'fail', detail: 'not-running' };

	if (!(53 in (udp ?? [])))
		return { status: 'fail', detail: 'not-listening' };

	return { status: 'ok' };
}

/**
 * Health checks while confirming. A check is required only if it was `ok` just before apply
 * (`baseline`), so a WAN that was already down never triggers a rollback. A required check that
 * is not ok is `pending` during its grace period and `fail` after it; the first failing id is
 * returned as `failed` and the plugin rolls back.
 */
function evaluate(baseline, observed, elapsed, timeout) {
	const checks = [];
	let failed = null;

	for (let id in CHECKS) {
		const b = baseline?.[id], o = observed?.[id] ?? { status: 'fail', detail: 'unavailable' };

		if (b?.status != 'ok') {
			push(checks, { id, status: 'skipped', detail: b?.status == 'skipped' ? b.detail : 'down-before' });
			continue;
		}

		if (o.status == 'ok') {
			push(checks, elapsed < SETTLE ? { id, status: 'pending' } : { id, status: 'ok' });
			continue;
		}

		const grace = min(GRACE[id], max(SETTLE, timeout - 5));
		const c = { id, status: elapsed < grace ? 'pending' : 'fail' };

		if (o.detail)
			c.detail = o.detail;

		if (c.status == 'fail')
			failed ??= id;

		push(checks, c);
	}

	return { checks, failed };
}

/** Checks to show right after apply. */
function initial_checks(baseline) {
	return evaluate(baseline, baseline, 0, TIMEOUT_MAX).checks;
}

/* ── state ───────────────────────────────────────────────────────────── */

/** Labels named in an apply event; more are left out. */
const MAX_EVENT_LABELS = 5;

function empty_state() {
	return { state: 'idle', labels: {} };
}

/** State after a successful `uci apply` with rollback. Times are monotonic seconds. */
function start(s, owner, timeout, changes, baseline, now) {
	return {
		state: 'confirming',
		owner,
		timeout,
		started: now,
		deadline: now + timeout,
		changes,
		baseline,
		checks: initial_checks(baseline),
		labels: s?.labels ?? {},
		last: s?.last,
	};
}

/** The labels of the owner's change set ("Internet", "DNS"), each once, at most MAX_EVENT_LABELS. */
function change_labels(s) {
	const out = [];

	for (let k, v in (s?.labels?.[s?.owner] ?? {}))
		if (type(v) == 'string' && length(v) && !(v in out) && length(out) < MAX_EVENT_LABELS)
			push(out, v);

	return out;
}

/**
 * backups (#255): the label of the copy orbo-apply has /usr/libexec/orbo-backup take just before
 * applying: the caller's change labels ("Wi-Fi, DNS"), '' when none.
 */
function backup_label(s, sid) {
	return join(', ', change_labels({ labels: s?.labels, owner: sid }));
}

/** State after the change set ended (kept, reverted, rolled back or failed). `at` is wall time. */
function finish(s, outcome, reason, at) {
	const last = { outcome, at, changes: s?.changes ?? 0 };
	const what = change_labels(s);

	if (length(what))
		last.labels = what;

	if (reason != null)
		last.reason = reason;

	const labels = s?.labels ?? {};

	// Kept changes are committed: their labels are done. Otherwise rpcd restores the delta
	// into the owner's session, so the labels stay for "Try again".
	if (outcome == 'kept' && s?.owner)
		delete labels[s.owner];

	return { state: 'idle', labels, last };
}

/** Outcome when rpcd no longer has a pending apply although we were confirming. */
function vanished(s, now) {
	return now >= (s?.deadline ?? 0) - 2
		? ['rolled-back', 'timeout']
		: ['failed', 'lost'];
}

/** Remembers `label` for the keys of one stage call. */
function remember_labels(s, sid, keys_, label) {
	s.labels ??= {};

	if (label == null || !length(keys_))
		return s;

	const mine = s.labels[sid] ?? {};

	for (let k in keys_)
		if (k != null)
			mine[k] = label;

	delete s.labels[sid];

	// Oldest sessions first (insertion order), so the newest stays when pruning.
	while (length(s.labels) >= MAX_LABEL_SESSIONS)
		delete s.labels[keys(s.labels)[0]];

	s.labels[sid] = mine;

	return s;
}

function forget_labels(s, sid) {
	if (s?.labels)
		delete s.labels[sid];

	return s;
}

/**
 * ApplyStatus for the UI. `busy` is the in-flight operation ('applying', 'rolling-back')
 * or null; `staged` is the caller's number of staged changes; `now` is monotonic seconds.
 */
function view(s, busy, staged, now) {
	let v;

	if (s?.state == 'confirming')
		v = {
			state: 'confirming',
			changes: s.changes,
			timeout: s.timeout,
			seconds_left: max(0, s.deadline - now),
			checks: s.checks ?? [],
		};
	else
		v = { state: (staged ?? 0) > 0 ? 'staged' : 'idle', changes: staged ?? 0, checks: [] };

	if (busy == 'applying' || busy == 'rolling-back')
		v.state = busy;

	if (s?.last)
		v.last = s.last;

	return v;
}

export {
	CONFIGS,
	CHECKS,
	TIMEOUT_DEFAULT,
	TIMEOUT_MIN,
	TIMEOUT_MAX,
	MAX_OPS,
	MAX_LABEL,
	GRACE,
	SETTLE,
	MAX_LABEL_SESSIONS,
	validate_ops,
	configs_of,
	first_op_with,
	validate_against,
	op_call,
	label_key,
	same_value,
	sim_of,	// history (#399)
	sim_entry,
	stage_plan,
	resolve_op,
	rename_labels,
	prune_labels,
	parse_changes,
	count_changes,
	normalize_timeout,
	check_wan,
	check_lan,
	listen_ports,
	proc_net_ports,
	check_ui,
	check_dns,
	evaluate,
	initial_checks,
	empty_state,
	start,
	finish,
	vanished,
	change_labels,
	backup_label,
	remember_labels,
	forget_labels,
	view
};
