// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The event recorder's ring buffer in RAM (#63), shared by the hotplug writer
// (/usr/libexec/orbo-event), the safe-apply plugin and the orbo.events plugin.
// Installed as /usr/share/ucode/orbo/eventlog.uc ('orbo.eventlog').
//
// Layout of the directory (default /tmp/orbo/events, tmpfs, mode 0700):
//   log     current segment, one JSON event per line, appended
//   log.1   previous segment
//   seq     last id handed out
//   lock    flock(2) target: writers take it exclusive, readers shared
// When `log` would grow past `segment` bytes it is renamed over `log.1` (atomic) and a new
// `log` starts, so the buffer never holds more than 2 × segment bytes (64 KiB by default,
// a few hundred events). Hotplug scripts run concurrently: every write happens under the lock.
// Nothing survives a reboot, on purpose (no flash wear).
//
// The fs module is passed in (`create(fs, dir)`) so the host unit tests can use an in-memory one.

'use strict';

import * as E from 'orbo.events';

const DIR = '/tmp/orbo/events';

/** Bytes per segment; the buffer holds at most two. */
const SEGMENT = 32768;

function parent(path) {
	const m = match(path, /^(.*)\/[^\/]+\/?$/);

	return m && length(m[1]) ? m[1] : null;
}

/**
 * A store on `fs` (the ucode fs module or a fake) in `dir`.
 * opts.segment overrides SEGMENT (tests).
 */
function create(fs, dir, opts) {
	dir ??= DIR;

	const segment = opts?.segment ?? SEGMENT;
	const cur = `${dir}/log`, old = `${dir}/log.1`, seqf = `${dir}/seq`, lockf = `${dir}/lock`;

	// A file system without these (the minimal fs stub of other host unit tests) records nothing.
	let usable = true;

	for (let f in ['stat', 'open', 'readfile', 'rename', 'mkdir'])
		if (type(fs?.[f]) != 'function')
			usable = false;

	function ensure_dir() {
		const p = parent(dir);

		if (p && !fs.stat(p))
			fs.mkdir(p, 0755);

		if (!fs.stat(dir))
			fs.mkdir(dir, 0700);
	}

	/** Runs fn() holding the lock ('x' or 's'); without a lock file (read-only, gone) runs it anyway. Errors → null. */
	function locked(mode, fn) {
		const l = fs.open(lockf, 'a', 0600);

		if (l && type(l.lock) == 'function')
			l.lock(mode);

		let r = null;

		// ucode has no `finally`: an exception releases the lock too, then the caller gets null.
		try {
			r = fn();
		}
		catch (e) {
			warn(`orbo.eventlog: ${e}\n`);
			r = null;
		}

		if (l) {
			if (type(l.lock) == 'function')
				l.lock('u');

			l.close();
		}

		return r;
	}

	/**
	 * Stores one event (see orbo.events normalize()); `ts` defaults to `now`.
	 * Returns the stored event with its id, or null when it is invalid or cannot be written.
	 */
	function record(e, now) {
		if (!usable || type(e) != 'object')
			return null;

		const copy = { ...e, ts: e.ts ?? now };

		delete copy.id;

		if (!E.normalize(copy))
			return null;

		ensure_dir();

		return locked('x', () => {
			const seq = (int(trim(fs.readfile(seqf) ?? '0')) || 0) + 1;

			copy.id = sprintf('r%08x', seq);

			const j = E.encode(copy);

			// Newline before and after: a line torn by a killed writer never swallows a neighbour.
			const line = j ? `\n${j}\n` : '';

			if (!length(line))
				return null;

			const st = fs.stat(cur);

			if (st && st.size + length(line) > segment)
				fs.rename(cur, old);

			const f = fs.open(cur, 'a', 0600);

			if (!f)
				return null;

			f.write(line);
			f.close();

			const s = fs.open(`${seqf}.tmp`, 'w', 0600);

			if (s) {
				s.write(`${seq}\n`);
				s.close();
				fs.rename(`${seqf}.tmp`, seqf);
			}

			return E.normalize(copy);
		});
	}

	/** Every stored event, oldest first. */
	function read() {
		if (!usable || !fs.stat(dir))
			return [];

		return locked('s', () => [...E.decode(fs.readfile(old)), ...E.decode(fs.readfile(cur))]) ?? [];
	}

	/** Bytes currently held (both segments). */
	function size() {
		if (!usable)
			return 0;

		return (fs.stat(old)?.size ?? 0) + (fs.stat(cur)?.size ?? 0);
	}

	return { record, read, size, dir, segment };
}

export { DIR, SEGMENT, create };
