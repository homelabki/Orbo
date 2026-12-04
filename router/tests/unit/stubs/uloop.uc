// Fake 'uloop' module for unit tests (firmware #252): run() runs what the fake uclient queued
// (global.FAKE.loop), end() stops; timers never fire (FAKE.http answers at once).
'use strict';

function init() {
	return true;
}

function run() {
	global.FAKE.loop ??= [];

	while (length(global.FAKE.loop) && !global.FAKE.loop_ended)
		shift(global.FAKE.loop)();

	global.FAKE.loop = [];
	global.FAKE.loop_ended = false;
	return 0;
}

function end() {
	global.FAKE.loop_ended = true;
}

function timer(ms, cb) {
	return { cancel: () => true };
}

export { init, run, end, timer };
