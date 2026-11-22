// Fake 'fs' module for unit tests: an in-memory file system in global.FAKE.files.
'use strict';

export function readfile(path) {
	return global.FAKE.files[path];
}

export function open(path, mode, perm) {
	let buf = '';

	return {
		write: (s) => { buf += s; return length(s); },
		close: () => { global.FAKE.files[path] = buf; global.FAKE.perms ??= {}; global.FAKE.perms[path] = perm; return true; },
	};
}

export function rename(from, to) {
	global.FAKE.files[to] = global.FAKE.files[from];
	delete global.FAKE.files[from];
	return true;
}

export function mkdir(path, mode) {
	return true;
}
