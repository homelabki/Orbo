// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// In-memory stand-in for the parts of OpenWrt the safe-apply plugin talks to:
// rpcd's `uci` object (per-session deltas, apply/confirm/rollback with one global apply_sid,
// as in rpcd uci.c), netifd's interface dump, procd's service list, files and the clock.
// The fake ubus connection queues `defer` calls; flush() runs them like rpcd's event loop.

'use strict';

const OK = 0, INVALID = 2, NOT_FOUND = 4, NO_DATA = 5, DENIED = 6;

function clone(v) {
	return json(sprintf('%J', v));
}

function make() {
	const F = {
		now: 1000,
		wall: 1795350000,
		files: {},
		uciconf: {},
		dump: null,
		services: {},
		committed: {},
		delta: {},
		snapshot: null,
		apply_sid: null,
		queue: [],
		log: [],
		inject: {},
		objects: {},
		deferred: null,
		counter: 0,
	};

	function sections(sid, config) {
		if (F.committed[config] == null && F.delta[sid]?.[config] == null)
			return null;

		const out = keys(F.committed[config] ?? {});

		for (let e in F.delta[sid]?.[config] ?? []) {
			if ((e[0] == 'add' || (e[0] == 'set' && length(e) == 3)) && !(e[1] in out))
				push(out, e[1]);
			else if (e[0] == 'remove' && length(e) == 2)
				splice(out, index(out, e[1]), 1);
		}

		return out;
	}

	/** Section values as rpcd's `uci get` returns them: committed config with the session delta replayed. */
	function view(sid, config, names) {
		const values = {};
		let i = 0;

		for (let n, sec in F.committed[config] ?? {})
			values[n] = { '.anonymous': false, '.type': sec?.['.type'] ?? 'section', ...(sec ?? {}), '.name': n, '.index': i++ };

		for (let e in F.delta[sid]?.[config] ?? []) {
			if (e[0] == 'add')
				values[e[1]] = { '.anonymous': false, '.type': e[2], '.name': e[1], '.index': i++ };
			else if (e[0] == 'set' && length(e) == 3)
				values[e[1]] ??= { '.anonymous': false, '.type': e[2], '.name': e[1], '.index': i++ };
			else if (e[0] == 'set' && values[e[1]])
				values[e[1]][e[2]] = e[3];
			else if (e[0] == 'remove' && length(e) == 2)
				delete values[e[1]];
			else if (e[0] == 'remove' && values[e[1]])
				delete values[e[1]][e[2]];
		}

		for (let n in keys(values))
			if (!(n in names))
				delete values[n];

		return values;
	}

	function stage(sid, config, entries) {
		F.delta[sid] ??= {};
		F.delta[sid][config] ??= [];

		for (let e in entries)
			push(F.delta[sid][config], e);
	}

	function uci(method, a) {
		const sid = a.ubus_rpc_session;

		if (F.inject[method] != null) {
			const rc = F.inject[method];

			delete F.inject[method];
			return [rc, null];
		}

		switch (method) {
		case 'get': {
			const names = sections(sid, a.config);

			if (names == null)
				return [NOT_FOUND, null];

			return [OK, { values: view(sid, a.config, names) }];
		}

		case 'set': {
			if (!(a.section in (sections(sid, a.config) ?? [])))
				return [NOT_FOUND, null];

			const entries = [];

			for (let k, v in a.values)
				push(entries, ['set', a.section, k, v]);

			stage(sid, a.config, entries);
			return [OK, null];
		}

		case 'add': {
			const name = a.name ?? sprintf('cfg%06x', ++F.counter);

			if (name in (sections(sid, a.config) ?? []))
				return [INVALID, null];

			const entries = [['add', name, a.type]];

			for (let k, v in a.values ?? {})
				push(entries, ['set', name, k, v]);

			stage(sid, a.config, entries);
			return [OK, { section: name }];
		}

		case 'delete': {
			if (!(a.section in (sections(sid, a.config) ?? [])))
				return [NOT_FOUND, null];

			if (a.options)
				stage(sid, a.config, map(a.options, (o) => ['remove', a.section, o]));
			else
				stage(sid, a.config, [['remove', a.section]]);

			return [OK, null];
		}

		case 'order': {
			const entries = [];

			for (let i = 0; i < length(a.sections); i++)
				push(entries, ['order', a.sections[i], i]);

			stage(sid, a.config, entries);
			return [OK, null];
		}

		case 'changes': {
			const changes = {};

			for (let c, list in F.delta[sid] ?? {})
				if (length(list))
					changes[c] = list;

			return [OK, { changes }];
		}

		case 'revert':
			if (F.delta[sid])
				delete F.delta[sid][a.config];

			return [OK, null];

		case 'apply': {
			if (F.apply_sid && a.rollback)
				return [DENIED, null];

			let n = 0;

			for (let c, list in F.delta[sid] ?? {})
				n += length(list);

			if (!n)
				return [NO_DATA, null];

			F.snapshot = clone(F.delta[sid]);
			F.applied = clone(F.delta[sid]);
			F.delta[sid] = {};

			if (a.rollback) {
				F.apply_sid = sid;
				F.timeout = a.timeout;
			}

			return [OK, null];
		}

		case 'confirm':
			if (!F.apply_sid)
				return [NO_DATA, null];

			if (F.apply_sid != sid)
				return [DENIED, null];

			F.apply_sid = null;
			F.snapshot = null;
			return [OK, null];

		case 'rollback':
			if (!F.apply_sid)
				return [NO_DATA, null];

			if (F.apply_sid != sid)
				return [DENIED, null];

			F.expire();
			return [OK, null];
		}

		return [INVALID, null];
	}

	/** rpcd's rollback timer firing (also what `uci rollback` does). */
	F.expire = () => {
		if (F.apply_sid)
			F.delta[F.apply_sid] = F.snapshot;

		F.apply_sid = null;
		F.snapshot = null;
		F.applied = null;
	};

	F.call = (object, method, args) => {
		push(F.log, `${object}.${method}`);

		if (object == 'network.interface' && method == 'dump')
			return F.dump;

		// wizard (#35): netifd's wireless status.
		if (object == 'network.wireless' && method == 'status')
			return F.wireless;

		// dns (#56): dnsmasq's counters (null: dnsmasq without ubus).
		if (object == 'dnsmasq' && method == 'metrics')
			return F.metrics;

		if (object == 'service' && method == 'list') {
			const r = {};

			if (F.services[args.name])
				r[args.name] = { instances: F.services[args.name] };

			return r;
		}

		const fn = F.objects?.[`${object}.${method}`];

		if (fn)
			return fn(args);

		die(`fake ubus: synchronous call to ${object}.${method} (would deadlock inside rpcd if it is rpcd's own object)`);
	};

	F.defer = (object, method, args, cb) => {
		push(F.log, `${object}.${method}`);

		// wizard (#35): other rpcd objects served by a loaded plugin (`orbo.apply`), see F.serve.
		if (F.objects?.[object]) {
			push(F.queue, () => F.objects[object](method, clone(args), cb));
			return 'deferred';
		}

		if (object != 'uci') {
			// Other objects served by rpcd (luci-rpc, iwinfo, orbo.apply): F.deferred[object](method, args, cb).
			const fn = F.deferred?.[object];

			if (!fn)
				die(`fake ubus: unexpected defer ${object}.${method}`);

			push(F.queue, () => fn(method, clone(args), cb));
			return 'deferred';
		}

		push(F.queue, () => {
			const r = uci(method, clone(args));
			cb(r[0], r[1]);
		});

		return 'deferred';
	};

	/** wizard (#35): serve `object` from a plugin table ({ method: { call } }), replies through cb(rc, data). */
	F.serve = (object, methods) => {
		F.objects ??= {};
		F.objects[object] = (method, args, cb) => {
			let replied = false;
			const req = {
				args,
				reply: (data, code) => {
					if (replied)
						die('Reply has already been sent');

					replied = true;
					cb(code ?? OK, data);
				},
				defer: () => 'deferred',
			};
			const ret = methods[method].call(req);

			if (type(ret) == 'object' && !replied)
				req.reply(ret, OK);
		};
	};

	/*
	 * idempotent staging (#245): the session delta as libuci files under /var/run/rpcd/uci-<sid>/,
	 * one line per entry: `[cmd]config.section[.option][='value']`, the value JSON-encoded so
	 * arrays and ints survive the round trip (the plugin only reads the keys).
	 */
	const PREFIX = { set: '', add: '+', remove: '-', order: '^', 'list-add': '|', 'list-del': '~', rename: '@' };
	const CMD = { '': 'set', '+': 'add', '-': 'remove', '^': 'order', '|': 'list-add', '~': 'list-del', '@': 'rename' };
	const DELTA = /^\/var\/run\/rpcd\/uci-([^\/]+)\/([^\/]+)$/;

	function to_text(config, list) {
		let t = '';

		for (let e in list) {
			const opt = length(e) == 4 || (length(e) == 3 && e[0] == 'remove');
			const val = length(e) == 4 ? e[3] : (length(e) == 3 && e[0] != 'remove' ? e[2] : null);

			t += `${PREFIX[e[0]]}${config}.${e[1]}${opt ? '.' + e[2] : ''}`;
			t += val != null ? `='${replace(sprintf('%J', val), "'", "'\\''")}'\n` : '\n';
		}

		return t;
	}

	function from_text(text) {
		const out = [];

		for (let line in split(text, '\n')) {
			const m = match(line, /^([-+@^|~]?)[^.=]+\.([^.=]+)(\.([^.=]+))?(='(.*)')?$/);

			if (!m)
				continue;

			const e = [CMD[m[1]], m[2]];

			if (m[4] != null)
				push(e, m[4]);

			if (m[5] != null)
				push(e, json(replace(m[6], "'\\''", "'")));

			push(out, e);
		}

		return out;
	}

	F.vfs = {
		read: (path) => {
			const m = match(path, DELTA);
			const list = m ? F.delta[m[1]]?.[m[2]] : null;

			return list != null ? to_text(m[2], list) : null;
		},
		write: (path, text) => {
			const m = match(path, DELTA);

			if (!m)
				return false;

			F.delta[m[1]] ??= {};
			F.delta[m[1]][m[2]] = from_text(text ?? '');
			return true;
		},
	};

	F.flush = () => {
		while (length(F.queue))
			shift(F.queue)();
	};

	return F;
}

export { make };
