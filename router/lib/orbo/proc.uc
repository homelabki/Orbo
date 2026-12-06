// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Process liveness (#241) for the rpcd plugins: by a process's executable, the link
// /proc/<pid>/exe. Not /proc/<pid>/cmdline, which proved unreliable on the router, nor a `pidof`
// subprocess from rpcd, which failed intermittently (#236). Unit-tested on the host with the fs
// stub (FAKE.links for the links, FAKE.listings['/proc'] for the process list).
//
// A library cannot import the dynamic fs module, so the plugin passes it in:
//   const P = proc(fs)     fs: { readlink, lsdir, realpath } (the fs module, or `import`ed functions)
//   P.exe_of(pid)          → the executable's path, or null (no such process, kernel thread)
//   P.pid_running(pid, exe) → whether process `pid` runs `exe` (a path or a list of paths)
//   P.find_exe(exe)        → the pid (a string) of a process running `exe`, or null
//   P.real(path)           → `path` with its symbolic links resolved (itself when it cannot be)
//   P.alive(pid, exe, started, grace_s) → whether a detached job started at `started` (epoch s) still
//                            runs (#339): its pid runs `exe`, or the job is younger than `grace_s`
//                            (GRACE by default) and its pid is any live process (the forked shell
//                            before its exec) or not written yet (null or ''). Older jobs need `exe`,
//                            so a reused pid never counts.

'use strict';

const PID = /^[1-9][0-9]*$/;

/** Seconds a detached job may take to write its pid and exec its program (#335, #339). */
const GRACE = 10;

function proc(fs) {
	function exe_of(pid) {
		if (!match(`${pid}`, PID))
			return null;

		const exe = fs.readlink(`/proc/${pid}/exe`);

		// A binary replaced while it runs (an upgrade) reads "<path> (deleted)".
		return type(exe) == 'string' ? replace(exe, / \(deleted\)$/, '') : null;
	}

	function pid_running(pid, exe) {
		const path = exe_of(pid);

		return path != null && (type(exe) == 'array' ? index(exe, path) >= 0 : path == exe);
	}

	function find_exe(exe) {
		for (let pid in fs.lsdir('/proc') ?? [])
			if (pid_running(pid, exe))
				return pid;

		return null;
	}

	function real(path) {
		return fs.realpath(path) ?? path;
	}

	function alive(pid, exe, started, grace_s) {
		const age = time() - (index(['int', 'double'], type(started)) >= 0 ? started : 0);
		const young = age >= 0 && age < (grace_s ?? GRACE);
		const id = pid == null ? '' : trim(`${pid}`);

		if (id == '' || id == '0')
			return young;

		return pid_running(id, exe) || (young && exe_of(id) != null);
	}

	return { exe_of, pid_running, find_exe, real, alive };
}

export { proc, GRACE };
