// Fake 'fs' module for unit tests: an in-memory file system in global.FAKE.files.
'use strict';

function readfile(path) {
	return global.FAKE.files[path];
}

function open(path, mode, perm) {
	let buf = '';

	return {
		write: (s) => { buf += s; return length(s); },
		close: () => { global.FAKE.files[path] = buf; global.FAKE.perms ??= {}; global.FAKE.perms[path] = perm; return true; },
	};
}

function rename(from, to) {
	global.FAKE.files[to] = global.FAKE.files[from];
	delete global.FAKE.files[from];
	return true;
}

function mkdir(path, mode) {
	return true;
}

/** True for a file in FAKE.files or a directory in FAKE.dirs. */
function access(path) {
	return global.FAKE.files[path] != null || global.FAKE.dirs?.[path] != null;
}

/** Directory listing from FAKE.dirs ({ path: [names] }), null when absent. */
function lsdir(path) {
	return global.FAKE.dirs?.[path];
}

export { readfile, open, rename, mkdir, access, lsdir };
