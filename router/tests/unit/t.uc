// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Minimal test helpers for router/tests/unit (run by router/tests/unit/run.sh).

'use strict';

let failures = 0, passed = 0, current = '';

function test(name, fn) {
	current = name;

	try {
		fn();
	}
	catch (e) {
		failures++;
		printf('FAIL %s: exception %s\n%s\n', name, e, e?.stacktrace?.[0]?.context ?? '');
	}
}

function eq(actual, expected, what) {
	const a = sprintf('%J', actual), b = sprintf('%J', expected);

	if (a == b) {
		passed++;
		return true;
	}

	failures++;
	printf('FAIL %s%s\n  expected %s\n  actual   %s\n', current, what ? ` (${what})` : '', b, a);
	return false;
}

function ok(cond, what) {
	return eq(!!cond, true, what);
}

function done() {
	printf('%d passed, %d failed\n', passed, failures);
	exit(failures ? 1 : 0);
}

export { test, eq, ok, done };
