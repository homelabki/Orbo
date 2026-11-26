// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives the rpcd plugin router/ucode/orbo-fleet.uc (#79): list, add, rename, remove against the
// fake file system; the list lands in /etc/orbo/fleet.json (mode 0600, written through a temp file).

'use strict';

import { test, eq, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_UNKNOWN_ERROR: 9,
})
	global[k] = v;

const FILE = '/etc/orbo/fleet.json';
const T0 = 1795350000;

global.FAKE = { wall: T0, files: {} };
global.time = () => global.FAKE.wall;

const here = sourcepath(0, true);
const api = loadfile(here + '/../../ucode/orbo-fleet.uc')()['orbo.fleet'];

function call(method, args) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => push(replies, { code: code ?? 0, data }),
	};
	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

test('an empty list without a file', () => {
	eq(call('list'), { code: 0, data: { routers: [] } });
	eq(global.FAKE.files[FILE], null, 'list writes nothing');
});

test('add, list, rename, remove', () => {
	eq(call('add', { address: '192.168.1.2', name: 'Garage' }), { code: 0, data: { id: 'r1', name: 'Garage', address: '192.168.1.2', added: T0 } });
	eq(call('add', { address: '10.20.0.1', name: 'Cabin' }).data.id, 'r2');
	eq(global.FAKE.perms[FILE + '.tmp'], 0600);
	eq(global.FAKE.files[FILE + '.tmp'], null, 'renamed into place');
	eq(json(global.FAKE.files[FILE]).next, 3);
	eq(map(call('list').data.routers, (r) => r.name), ['Garage', 'Cabin']);

	eq(call('rename', { id: 'r1', name: 'Workshop' }).data.name, 'Workshop');
	eq(call('list').data.routers[0].name, 'Workshop');

	eq(call('remove', { id: 'r2' }).data.id, 'r2');
	eq(map(call('list').data.routers, (r) => r.id), ['r1']);
});

test('errors carry a kind, a status and fields', () => {
	eq(call('add', { address: '192.168.1.2' }), { code: 2, data: { error: { kind: 'invalid', message: '192.168.1.2 is already in the list', fields: { address: 'exists' } } } });
	eq(call('add', { address: 'not an address' }).data.error.fields, { address: 'bad-value' });
	eq(call('add', {}).data.error.fields, { address: 'required' });
	eq(call('rename', { id: 'r42', name: 'x' }).code, 4);
	eq(call('remove', { id: '' }).data.error.fields, { id: 'required' });
	eq(length(call('list').data.routers), 1, 'nothing changed');
});

done();
