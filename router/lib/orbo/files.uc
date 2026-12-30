// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// File and command helpers shared by the rpcd plugins (router/ucode/) and the one-shot scripts
// (router/libexec/), #325. A library cannot import the dynamic fs module, so the caller passes it in
// (as for orbo.proc):
//   const F = files(fs)     fs: the fs module, or an object of the `import`ed functions each
//                           helper uses (readfile; open, rename; popen; mkdir, rmdir, stat)
//   F.load(path)            → the JSON in `path`, or null (absent, unreadable, not JSON)
//   F.save(path, data)      writes `data` as JSON, 0600, atomically (temp file + rename) → true/false
//   F.run(cmd)              → [stdout, exit status] of a shell command ([null, -1] when it cannot start)
//   F.lock(path, stale, tries, wait_ms)
//                           mkdir lock: true when taken. A lock older than `stale` seconds (a run that
//                           died: power cut, OOM kill) is broken. `tries` (default 1) attempts,
//                           `wait_ms` apart. Released with fs.rmdir(path).
// big_endian(fs) → true on a big-endian CPU (MIPS switches of the realtek target, ath79; #403). The kernel
//   prints the addresses of /proc/net/tcp in host byte order: orbo.ports tcp_peers, orbo.terminal listening.
// sh_quote(s) needs no fs: `s` single-quoted for /bin/sh.
// Installed as /usr/share/ucode/orbo/files.uc, imported as 'orbo.files'.

'use strict';

/** EI_DATA of the running interpreter's ELF header: 1 little endian, 2 big endian. */
function big_endian(fs) {
	const f = fs.open('/proc/self/exe', 'r');

	if (!f)
		return false;

	const head = f.read(6);

	f.close();

	return type(head) == 'string' && length(head) == 6 && ord(head, 5) == 2;
}

function files(fs) {
	function load(path) {
		try {
			return json(fs.readfile(path) ?? 'null');
		}
		catch (e) {
			return null;
		}
	}

	function save(path, data) {
		const tmp = `${path}.tmp`;
		const f = fs.open(tmp, 'w', 0600);

		if (!f)
			return false;

		f.write(sprintf('%J', data));
		f.close();

		return fs.rename(tmp, path);
	}

	function run(cmd) {
		const p = fs.popen(cmd, 'r');

		if (!p)
			return [null, -1];

		const out = p.read('all');

		return [out, p.close()];
	}

	function lock(path, stale, tries, wait_ms) {
		tries ??= 1;

		for (let i = 0; i < tries; i++) {
			if (fs.mkdir(path, 0700))
				return true;

			const s = fs.stat(path);

			if (s && time() - s.mtime > stale) {
				fs.rmdir(path);

				if (fs.mkdir(path, 0700))
					return true;
			}
			else if (i + 1 < tries) {
				sleep(wait_ms);
			}
		}

		return false;
	}

	return { load, save, run, lock };
}

function sh_quote(s) {
	return "'" + replace(`${s}`, "'", "'\\''") + "'";
}

export { files, sh_quote, big_endian };
