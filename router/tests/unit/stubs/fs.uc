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

// wizard (#35): more of 'fs'. popen goes to global.FAKE.popen(cmd, input) → { out, rc }.
function writefile(path, data) {
	global.FAKE.files[path] = `${data}`;
	return length(`${data}`);
}

function unlink(path) {
	const had = path in global.FAKE.files;

	delete global.FAKE.files[path];
	return had;
}

function access(path) {
	return path in global.FAKE.files;
}

function popen(cmd, mode) {
	let input = '', res = null;

	push(global.FAKE.commands ??= [], cmd);

	// Runs once: on read (mode 'r') or on close (after the input was written).
	const run = () => res ??= (global.FAKE.popen ? global.FAKE.popen(cmd, input) : null) ?? { out: '', rc: 0 };

	return {
		write: (s) => { input += s; return length(s); },
		read: () => run().out ?? '',
		close: () => run().rc ?? 0,
	};
}

export { readfile, open, rename, mkdir, writefile, unlink, access, popen };
