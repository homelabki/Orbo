// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.files (#325): JSON files, commands, mkdir locks and shell quoting, with the fs stub.

'use strict';

import { test, eq, ok, done } from 't';
import * as fs from 'fs';
import { files, sh_quote } from 'orbo.files';

const F = files(fs);

let slept = [];

global.time = () => global.FAKE.wall;
global.sleep = (ms) => push(slept, ms);

function fake() {
	global.FAKE = { wall: 1000, files: {}, dirs: {} };
	slept = [];
}

test('load: JSON, or null when absent or broken', () => {
	fake();
	global.FAKE.files['/a.json'] = '{"x":1}';
	global.FAKE.files['/bad.json'] = '{x';
	eq(F.load('/a.json'), { x: 1 });
	eq(F.load('/bad.json'), null);
	eq(F.load('/none.json'), null);
});

test('save: JSON through a 0600 temp file', () => {
	fake();
	ok(F.save('/s.json', { a: [1, 'b'] }));
	eq(json(global.FAKE.files['/s.json']), { a: [1, 'b'] });
	eq(global.FAKE.perms['/s.json.tmp'], 0600);
	eq(global.FAKE.files['/s.json.tmp'], null, 'renamed');
	eq(F.load('/s.json'), { a: [1, 'b'] }, 'round trip');
});

test('run: output and exit status', () => {
	fake();
	global.FAKE.popen = (cmd) => cmd == 'ok' ? { out: 'hi\n', rc: 0 } : { out: '', rc: 3 };
	eq(F.run('ok'), ['hi\n', 0]);
	eq(F.run('nope'), ['', 3]);
	eq(files({ popen: () => null }).run('x'), [null, -1], 'cannot start');
});

test('lock: taken once, a stale one is broken', () => {
	fake();
	ok(F.lock('/run/lock', 300));
	ok(!F.lock('/run/lock', 300), 'held');
	eq(slept, [], 'one try: no wait');

	global.FAKE.wall += 301;
	ok(F.lock('/run/lock', 300), 'stale: broken and taken');
	eq(global.FAKE.dirs['/run/lock'], 1301, 'taken anew');

	ok(fs.rmdir('/run/lock'));
	ok(F.lock('/run/lock', 300), 'released');
});

test('lock: several tries wait between them, not after the last', () => {
	fake();
	ok(F.lock('/l', 60));
	ok(!F.lock('/l', 60, 3, 250));
	eq(slept, [250, 250]);
});

test('sh_quote: single quotes, embedded quotes escaped', () => {
	eq(sh_quote("it's"), "'it'\\''s'");
	eq(sh_quote('a b;$(x)'), "'a b;$(x)'");
	eq(sh_quote(42), "'42'");
});

done();
