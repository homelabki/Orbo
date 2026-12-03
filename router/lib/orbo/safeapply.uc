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
const CONFIGS = ['ddns', 'dhcp', 'firewall', 'https-dns-proxy', 'mwan3', 'network', 'orbo', 'system', 'wireless', 'orbo_parental', 'sqm', /* upnp (#51) */ 'upnpd', /* storage (#77) */ 'ksmbd', 'minidlna'];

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
const SECRET_OPTIONS = ['private_key', 'preshared_key', 'password_hash'];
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

	for (let c, names in existing) {
		have[c] = {};

		for (let n in names)
			have[c][n] = true;
	}

	for (let i = 0; i < length(ops); i++) {
		const op = ops[i], p = `ops.${i}.`, sections = have[op.config] ??= {};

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

/**
 * Converts rpcd `uci changes` output (`{ config: [[op, section, option?, value?], ...] }`)
 * into PendingChange objects. A 3-element entry carries an option for `remove`, and a
 * value for section-level `add`/`set`/`rename`/`order`.
 */
function parse_changes(changes, labels) {
	const out = [];

	labels ??= {};

	for (let config in sort(keys(changes ?? {}))) {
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

			// vpn (#54): WireGuard private and preshared keys never go back to the UI through diff;
			// storage (#170): nor the NT hash of an SMB user's password.
			if ((config == 'network' || config == 'ksmbd') && e.option in SECRET_OPTIONS && e.value != null)
				e.value = REDACTED;

			const label = labels[`${config}.${c[1]}`] ?? labels[config];

			if (label != null)
				e.label = label;

			push(out, e);
		}
	}

	return out;
}

function count_changes(changes) {
	let n = 0;

	for (let config, list in changes ?? {})
		n += length(list ?? []);

	return n;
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
	remember_labels,
	forget_labels,
	view
};
