// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure helpers shared by the plugins that turn a desired state into `orbo.apply` change ops
// (orbo.wizard #35, orbo.ports #25): reading a UCI config snapshot and building ops that leave out
// values that are already set. A snapshot is what `cursor().get_all(config)` returns, per config:
//   { network: { lan: { '.type': 'interface', '.name': 'lan', '.index': 3, proto: 'static', … }, … }, … }
// No I/O and no native modules (router/tests/unit runs it with a plain ucode).
// Installed as /usr/share/ucode/orbo/uciops.uc, imported as 'orbo.uciops'.

'use strict';

/* ── reading a snapshot ──────────────────────────────────────────────── */

/** Sections of `config` (of `type_` when given), in file order. */
function sections(cfg, config, type_) {
	const out = [];

	for (let name, s in cfg?.[config] ?? {})
		if (type(s) == 'object' && (type_ == null || s['.type'] == type_))
			push(out, s);

	return sort(out, (a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
}

/** String option (null when absent or a list). */
function opt(s, o) {
	const v = s?.[o];

	return type(v) == 'string' ? v : null;
}

/** List option; a plain option is split on whitespace (UCI lets both forms carry a list). */
function list(s, o) {
	const v = s?.[o];

	if (type(v) == 'array')
		return v;

	if (type(v) == 'string')
		return filter(split(v, /[ \t]+/), (x) => length(x));

	return [];
}

/**
 * An uplink that is turned off. Free's (#425, 'orbo.free') has `disabled 1` too, with `orbo_tunnel 1`: only netifd
 * must not see that section, the tunnel takes its name.
 */
function is_off(s) {
	return opt(s, 'disabled') == '1' && opt(s, 'orbo_tunnel') != '1';
}

/** The options that turn uplink section `s` off or on again. */
function off_values(s, off) {
	const tunnel = opt(s, 'orbo_tunnel') != null;

	return { disabled: off || tunnel ? '1' : '', ...(tunnel ? { orbo_tunnel: off ? '0' : '1' } : {}) };
}

/* ── addresses ───────────────────────────────────────────────────────── */

function is_ipv4(s) {
	if (type(s) != 'string')
		return false;

	const m = match(s, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);

	if (!m)
		return false;

	for (let i = 1; i <= 4; i++)
		if ((length(m[i]) > 1 && substr(m[i], 0, 1) == '0') || +m[i] > 255)
			return false;

	return true;
}

function ip_to_int(s) {
	const p = split(s, '.');

	return (+p[0] << 24) | (+p[1] << 16) | (+p[2] << 8) | +p[3];
}

function int_to_ip(n) {
	return sprintf('%d.%d.%d.%d', (n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255);
}

/** Number of addresses in a /mask. */
function block(mask) {
	return 1 << (32 - mask);
}

/** Network address of ip/mask, as an int. */
function net_of(ip, mask) {
	const n = ip_to_int(ip);

	return n - (n % block(mask));
}

function overlaps(a, b) {
	const m = min(a.mask, b.mask);

	return net_of(a.address, m) == net_of(b.address, m);
}

const NETMASKS = {};

for (let m = 0; m <= 32; m++)
	NETMASKS[int_to_ip(m ? (0xffffffff << (32 - m)) & 0xffffffff : 0)] = m;

/** { address, mask } from "a.b.c.d/nn", or from `ipaddr` + `netmask` options. Null when unreadable. */
function parse_cidr(v, netmask) {
	if (type(v) == 'array')
		v = v[0];

	if (type(v) != 'string')
		return null;

	const m = match(v, /^([0-9.]+)\/([0-9]+)$/);

	if (m)
		return (is_ipv4(m[1]) && +m[2] <= 32) ? { address: m[1], mask: +m[2] } : null;

	if (!is_ipv4(v))
		return null;

	const mask = netmask != null ? NETMASKS[netmask] : 24;

	return mask != null ? { address: v, mask } : null;
}

/** Address of interface section `s` (`ipaddr` in CIDR form or with `netmask`). */
function iface_cidr(s) {
	return parse_cidr(s?.ipaddr, opt(s, 'netmask'));
}

/* ── building ops ────────────────────────────────────────────────────── */

/** An empty string or list: removes the option. */
function is_empty(v) {
	return v == null || (type(v) == 'string' && !length(v)) || (type(v) == 'array' && !length(v));
}

function same_value(cur, v) {
	if (type(v) == 'array') {
		if (type(cur) == 'array')
			return join('\x00', cur) == join('\x00', v);

		return !length(v) && cur == null;
	}

	if (is_empty(v))
		return cur == null;

	return type(cur) == 'string' && cur == v;
}

function copy(v) {
	return json(sprintf('%J', v ?? null));
}

/**
 * Op builder against a snapshot. `set` and `ensure` leave out values the section already has and
 * merge into the earlier op for the same section, so building twice on one option keeps the last
 * value and the change list stays short. An empty string or list removes the option (as rpcd does).
 * `ops()` returns the ops, without `set`s that ended up empty.
 */
function builder(cfg) {
	const out = [];
	const pending = {};	// "config.section" → the op that last added or set it
	const deleted = {};	// "config.section" → deleted by this builder

	const b = { cfg };

	/** Section as the change set leaves it: null when absent or deleted here. */
	b.section = (config, name) => {
		const k = `${config}.${name}`;

		if (deleted[k])
			return null;

		if (pending[k]?.op == 'add')
			return { '.type': pending[k].type, '.name': name, ...pending[k].values };

		return cfg?.[config]?.[name];
	};

	/** The same with the options already `set` here merged in (an emptied option is absent). */
	b.now = (config, name) => {
		const s = b.section(config, name), op = pending[`${config}.${name}`];

		if (s == null || op?.op != 'set')
			return s;

		const r = { ...s };

		for (let o, v in op.values)
			if (is_empty(v))
				delete r[o];
			else
				r[o] = v;

		return r;
	};

	/** Sections of a type as the change set leaves them, those added here last. */
	b.sections = (config, type_) => {
		const r = [];

		for (let s in sections(cfg, config))
			if (b.has(config, s['.name']) && b.section(config, s['.name'])['.type'] == type_)
				push(r, b.now(config, s['.name']));

		for (let k, op in pending)
			if (op.op == 'add' && op.config == config && op.type == type_ && cfg?.[config]?.[op.name] == null)
				push(r, b.now(config, op.name));

		return r;
	};

	b.has = (config, name) => b.section(config, name) != null;

	b.set = (config, name, values) => {
		const k = `${config}.${name}`, base = cfg?.[config]?.[name];
		let op = pending[k];

		if (op == null) {
			op = { op: 'set', config, section: name, values: {} };
			push(out, op);
			pending[k] = op;
		}

		for (let o, v in values) {
			if (op.op == 'add') {
				if (is_empty(v))
					delete op.values[o];
				else
					op.values[o] = copy(v);
			}
			else if (same_value(base?.[o], v))
				delete op.values[o];
			else
				op.values[o] = copy(v);
		}
	};

	/** `set` on an existing section, else `add` it under this name with the non-empty values. */
	b.ensure = (config, type_, name, values) => {
		if (b.has(config, name))
			return b.set(config, name, values);

		const v = {};

		for (let o, x in values)
			if (!is_empty(x))
				v[o] = copy(x);

		const op = { op: 'add', config, type: type_, name, values: v };

		push(out, op);
		pending[`${config}.${name}`] = op;
		delete deleted[`${config}.${name}`];
	};

	/** Anonymous section (firewall rules, bridge VLANs). */
	b.add = (config, type_, values) => {
		const v = {};

		for (let o, x in values)
			if (!is_empty(x))
				v[o] = copy(x);

		push(out, { op: 'add', config, type: type_, values: v });
	};

	b.remove = (config, name) => {
		if (!b.has(config, name))
			return;

		const k = `${config}.${name}`;

		push(out, { op: 'delete', config, section: name });
		delete pending[k];
		deleted[k] = true;
	};

	/** Moves these sections to the top of the config, in this order. */
	b.order = (config, names) => push(out, { op: 'order', config, sections: [...names] });

	b.ops = () => filter(out, (op) => op.op != 'set' || length(op.values));

	return b;
}

/**
 * The snapshot `cfg` with `ops` applied: what a second builder needs to go on from the result of a first one.
 * Sections added without a name get one that starts with `#`; the order of sections is not followed.
 */
function applied(cfg, ops) {
	const out = {};
	let n = 0;

	for (let config, secs in cfg) {
		out[config] = secs == null ? null : {};

		for (let name, s in secs ?? {})
			out[config][name] = type(s) == 'object' ? { ...s, '.name': s['.name'] ?? name } : s;
	}

	for (let op in ops) {
		const secs = out[op.config] ??= {};

		if (op.op == 'add') {
			const name = op.name ?? `#${n}`;

			secs[name] = { '.type': op.type, '.name': name, '.index': 1000 + n++ };
		}
		else if (op.op == 'delete' && !length(op.options ?? [])) {
			delete secs[op.section];
			continue;
		}

		const s = secs[op.section ?? op.name ?? `#${n - 1}`];

		for (let o, v in op.values ?? {})
			if (is_empty(v))
				delete s[o];
			else
				s[o] = copy(v);

		for (let o in op.options ?? [])
			delete s[o];
	}

	return out;
}

/**
 * PendingChange list (docs/api.md) for ops, as `orbo.apply diff` shows them once staged. Sections of
 * anonymous adds are named "@<type>[+<n>]" since rpcd picks the real name when staging.
 */
function changes_of(ops, label) {
	const out = [];
	let n = 0;

	const add = (c) => {
		// Orange (#425): the line's authentication value, as in `orbo.apply diff`.
		if ((c.option == 'secretopts' || c.option == 'sendopts') && c.value != null)
			c.value = '(hidden)';

		if (label != null)
			c.label = label;

		push(out, c);
	};

	for (let op in ops) {
		switch (op.op) {
		case 'set':
			for (let o, v in op.values)
				add(is_empty(v)
					? { config: op.config, op: 'remove', section: op.section, option: o }
					: { config: op.config, op: 'set', section: op.section, option: o, value: v });
			break;

		case 'add': {
			const name = op.name ?? `@${op.type}[+${n++}]`;

			add({ config: op.config, op: 'add', section: name, value: op.type });

			for (let o, v in op.values ?? {})
				add({ config: op.config, op: 'set', section: name, option: o, value: v });

			break;
		}

		case 'delete':
			if (length(op.options ?? []))
				for (let o in op.options)
					add({ config: op.config, op: 'remove', section: op.section, option: o });
			else
				add({ config: op.config, op: 'remove', section: op.section });

			break;

		case 'order':
			for (let i = 0; i < length(op.sections); i++)
				add({ config: op.config, op: 'order', section: op.sections[i], value: `${i}` });

			break;
		}
	}

	return out;
}

/** Section names per config of a snapshot (input of safeapply.validate_against). */
function existing_of(cfg, configs) {
	const out = {};

	for (let c in configs)
		out[c] = keys(cfg?.[c] ?? {});

	return out;
}

/**
 * True when every part of `s` between dots has at most `max` characters. With a length() check, the way to
 * write "up to 63 letters": musl copies the pattern for each repetition of a bound such as {0,61}, and four
 * patterns of that kind took 15 MB in rpcd and in every cron job that loaded them (#403).
 */
function labels_fit(s, max) {
	for (let l in split(s, '.'))
		if (length(l) > max)
			return false;

	return true;
}

export { labels_fit, sections,
	opt,
	list,
	is_ipv4,
	ip_to_int,
	int_to_ip,
	block,
	net_of,
	overlaps,
	parse_cidr,
	iface_cidr,
	is_off,
	off_values,
	is_empty,
	same_value,
	builder,
	applied,
	changes_of,
	existing_of
};
