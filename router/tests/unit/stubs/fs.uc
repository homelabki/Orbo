// Fake 'fs' module for unit tests: an in-memory file system in global.FAKE.files.
'use strict';

function readfile(path) {
	// idempotent staging (#245): rpcd's session delta files, served by the fake rpcd (FAKE.vfs).
	const v = global.FAKE.vfs ? global.FAKE.vfs.read(path) : null;

	if (v != null)
		return v;

	return global.FAKE.files[path];
}

function open(path, mode, perm) {
	// apps (#236): read mode streams an existing fake file, null when it is absent.
	if (mode == 'r')
		return global.FAKE.files[path] == null ? null : { read: () => global.FAKE.files[path], close: () => true };

	// system (#66): append mode only when a test asks for it (FAKE.append), older tests expect overwrite.
	let buf = mode == 'a' && global.FAKE.append ? (global.FAKE.files[path] ?? '') : '';

	return {
		write: (s) => { buf += s; return length(s); },
		close: () => { global.FAKE.mtimes ??= {}; global.FAKE.mtimes[path] = global.FAKE.wall; global.FAKE.files[path] = buf; global.FAKE.perms ??= {}; global.FAKE.perms[path] = perm; return true; },
	};
}

function rename(from, to) {
	// idempotent staging (#245): a delta file written back goes to the fake rpcd.
	if (global.FAKE.vfs && global.FAKE.vfs.write(to, global.FAKE.files[from])) {
		delete global.FAKE.files[from];
		return true;
	}

	global.FAKE.files[to] = global.FAKE.files[from];
	delete global.FAKE.files[from];

	if (global.FAKE.mtimes?.[from] != null)
		global.FAKE.mtimes[to] = global.FAKE.mtimes[from];

	return true;
}

function mkdir(path, mode) {
	// traffic (#41): with FAKE.dirs set, directories exist and mkdir fails on an existing one.
	if (global.FAKE.dirs == null)
		return true;

	if (global.FAKE.dirs[path])
		return false;

	global.FAKE.dirs[path] = global.FAKE.wall;
	return true;
}

/* ── traffic (#41): directories, stat, access, popen ─────────────────── */

function rmdir(path) {
	if (!global.FAKE.dirs?.[path])
		return false;

	delete global.FAKE.dirs[path];
	return true;
}

function unlink(path) {
	if (global.FAKE.files[path] == null)
		return false;

	delete global.FAKE.files[path];
	return true;
}

function stat(path) {
	// terminal (#202): FAKE.stats { path: stat object } as is (a tty's atime and mtime).
	if (global.FAKE.stats?.[path])
		return global.FAKE.stats[path];

	// storage (#77): FAKE.devs { path: 'major:minor' } gives a mount point its device numbers.
	if (global.FAKE.devs?.[path]) {
		const n = split(global.FAKE.devs[path], ':');

		return { type: 'directory', dev: { major: int(n[0]), minor: int(n[1]) } };
	}

	if (global.FAKE.dirs?.[path])
		return { type: 'directory', mtime: global.FAKE.dirs[path] };

	if (global.FAKE.files[path] == null)
		return null;

	return { type: 'file', size: length(global.FAKE.files[path]), mtime: global.FAKE.mtimes?.[path] ?? global.FAKE.wall };
}

function access(path, mode) {
	return global.FAKE.files[path] != null || !!global.FAKE.dirs?.[path] || !!global.FAKE.exec?.[path];
}

/**
 * Runs global.FAKE.popen(cmd, input) → { out, rc }; the command line is logged in FAKE.cmds.
 * It runs once, on read (mode 'r') or on close, after the input was written (wizard #35: `passwd`).
 */
function popen(cmd, mode) {
	let input = '', res = null;

	global.FAKE.cmds ??= [];
	push(global.FAKE.cmds, cmd);

	const run = () => res ??= (global.FAKE.popen ? global.FAKE.popen(cmd, input) : null) ?? { out: '', rc: 127 };

	return {
		write: (s) => { input += s; return length(s); },
		read: () => run().out,
		close: () => run().rc,
	};
}

/**
 * Directory listings: ports (#25) from global.FAKE.listings ({ path: [names] }); clients (#40)
 * also from FAKE.dirs entries that are arrays. Null when absent.
 */
function lsdir(path) {
	const d = global.FAKE.dirs?.[path];

	if (global.FAKE.listings?.[path] != null)
		return global.FAKE.listings[path];

	if (type(d) == 'array')
		return d;

	// packages (#68): with FAKE.lsdirs, directories made with mkdir are listed too.
	if (global.FAKE.lsdirs && d) {
		const out = [];

		for (let k in keys(global.FAKE.dirs))
			if (index(k, `${path}/`) == 0 && index(substr(k, length(path) + 1), '/') < 0)
				push(out, substr(k, length(path) + 1));

		return out;
	}

	return null;
}

// wizard (#35)
function writefile(path, data) {
	global.FAKE.files[path] = `${data}`;
	return length(`${data}`);
}

// dns (#56): modes are not modelled; record the last one set per path.
function chmod(path, mode) {
	global.FAKE.modes ??= {};
	global.FAKE.modes[path] = mode;
	return true;
}

// storage (#77): symbolic links from FAKE.links ({ path: target }).
function readlink(path) {
	return global.FAKE.links?.[path];
}

// proc (#241): FAKE.links followed like the kernel would (relative targets from the link's directory).
function realpath(path) {
	for (let i = 0; i < 8 && global.FAKE.links?.[path] != null; i++) {
		const t = global.FAKE.links[path];

		path = substr(t, 0, 1) == '/' ? t : `${replace(path, /\/[^\/]*$/, '')}/${t}`;
	}

	return path;
}

export { realpath, readlink, readfile, open, rename, mkdir, rmdir, unlink, stat, access, popen, writefile, lsdir, chmod };
