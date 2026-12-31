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
		savedirs: {},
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
				values[e[1]] = { '.anonymous': true, '.type': e[2], '.name': e[1], '.index': i++ };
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

	/*
	 * #245: like rpcd (uci.c rpc_uci_set_savedir), the session delta lives in libuci files under
	 * /var/run/rpcd/uci-<dirname>/, dirname random per session and never the session id. They are
	 * mirrored there (one line per entry, values as JSON) so a plugin that looked for them under
	 * the session id would find nothing, as on a router.
	 */
	const PREFIX = { set: '', add: '+', remove: '-', order: '^', 'list-add': '|', 'list-del': '~', rename: '@' };

	function savedir(sid) {
		F.savedirs[sid] ??= sprintf('/var/run/rpcd/uci-%08x%08x', 0x5eed0000 + length(F.savedirs), (F.wall * 7919) & 0xffffffff);
		return F.savedirs[sid];
	}

	function mirror(sid, config) {
		const path = `${savedir(sid)}/${config}`;
		let t = '';

		for (let e in F.delta[sid]?.[config] ?? []) {
			const opt = length(e) == 4 || (length(e) == 3 && e[0] == 'remove');
			const val = length(e) == 4 ? e[3] : (length(e) == 3 && e[0] != 'remove' ? e[2] : null);

			t += `${PREFIX[e[0]]}${config}.${e[1]}${opt ? '.' + e[2] : ''}`;
			t += val != null ? `='${replace(sprintf('%J', val), "'", "'\\''")}'\n` : '\n';
		}

		if (length(t))
			F.files[path] = t;
		else
			delete F.files[path];
	}

	function stage(sid, config, entries) {
		F.delta[sid] ??= {};
		F.delta[sid][config] ??= [];

		for (let e in entries)
			push(F.delta[sid][config], e);

		mirror(sid, config);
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

			// As in rpcd: an anonymous section is an `add` entry, a named one a section `set`.
			const entries = [[a.name == null ? 'add' : 'set', name, a.type]];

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
			if (F.delta[sid]) {
				delete F.delta[sid][a.config];
				mirror(sid, a.config);
			}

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

			// change history (#399): with F.live, applying really changes the committed configs.
			if (F.live)
				F.commit(sid);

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

	/**
	 * change history (#399), F.live: writes the session's delta into the committed configs (one object
	 * for rpcd and the uci module) and names anonymous sections like libuci: position and content.
	 */
	F.commit = (sid) => {
		F.saved = clone(F.committed);

		const next = clone(F.committed);

		for (let config in keys(F.delta[sid] ?? {})) {
			const v = view(sid, config, sections(sid, config));
			let names = keys(v);

			for (let e in F.delta[sid][config])
				if (e[0] == 'order') {
					names = filter(names, (n) => n != e[1]);
					splice(names, e[2], 0, e[1]);
				}

			next[config] = {};

			for (let i = 0; i < length(names); i++) {
				const s = v[names[i]];

				delete s['.name'];
				delete s['.index'];
				F.name_section(next[config], names[i], s, i);
			}
		}

		F.committed = F.uciconf = next;
	};

	F.name_section = (cfg, name, s, i) => {
		let h = 5381;

		if (s['.anonymous']) {
			const t = sprintf('%J', s);

			for (let k = 0; k < length(t); k++)
				h = (h * 33 + ord(t, k)) & 0xffff;

			name = sprintf('cfg%02x%04x', i + 1, h);
		}

		cfg[name] = { ...s, '.index': i };
	};

	/** rpcd's rollback timer firing (also what `uci rollback` does). */
	F.expire = () => {
		if (F.apply_sid)
			F.delta[F.apply_sid] = F.snapshot;

		if (F.apply_sid && F.live)
			F.committed = F.uciconf = F.saved;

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

	F.flush = () => {
		while (length(F.queue))
			shift(F.queue)();
	};

	return F;
}

export { make };
