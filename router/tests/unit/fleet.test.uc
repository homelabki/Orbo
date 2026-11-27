// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.fleet (#79): address validation, ids, add / rename / remove, the 32-router cap, loading a
// damaged file.

'use strict';

import { test, eq, ok, done } from 't';
import * as F from 'orbo.fleet';

const addr = (s) => F.parse_address(s);

test('accepts IPv4, bracketed IPv6 and host names, with an optional port', () => {
	eq(addr('192.168.1.2'), { address: '192.168.1.2', host: '192.168.1.2', port: null });
	eq(addr(' 10.20.0.1:8080 '), { address: '10.20.0.1:8080', host: '10.20.0.1', port: 8080 });
	eq(addr('[FD00::1]'), { address: '[fd00::1]', host: '[fd00::1]', port: null });
	eq(addr('[fd00::1]:8889'), { address: '[fd00::1]:8889', host: '[fd00::1]', port: 8889 });
	eq(addr('[2001:db8:0:0:0:0:0:1]').address, '[2001:db8:0:0:0:0:0:1]');
	eq(addr('[::ffff:192.168.1.2]').address, '[::ffff:192.168.1.2]');
	eq(addr('[::1]').address, '[::1]');
	eq(addr('Garage.LAN').address, 'garage.lan');
	eq(addr('cabin:8888').address, 'cabin:8888');
	eq(addr('my-router-2').address, 'my-router-2');
});

test('refuses everything else', () => {
	eq(addr(null), { error: 'required' });
	eq(addr('  '), { error: 'required' });
	eq(addr(42), { error: 'bad-value' });
	for (let bad in [
		'fd00::1', '[fd00::1', '[fd00:::1]', '[1::2::3]', '[1:2:3:4:5:6:7:8:9]', '[1:2:3:4:5:6:7]', '[fe80::1%eth0]',
		'192.168.1.256', '192.168.1', '1.2.3.4.5', '10.0.0.1:0', '10.0.0.1:65536', '10.0.0.1:', '10.0.0.1:80a',
		'-router', 'router-', 'a..b', 'http://192.168.1.2', '192.168.1.2/ubus', 'my router', 'a_b',
	])
		eq(addr(bad), { error: 'bad-value' }, bad);
	eq(addr(`${join('.', map([1, 2, 3, 4, 5], () => 'abcdefghij'))}${join('', map([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22], () => '.abcdefghij'))}`).error, 'too-long');
});

test('names: optional, at most 64 characters, no control characters', () => {
	eq(F.check_name(null), null);
	eq(F.check_name(''), null);
	eq(F.check_name('Garage'), null);
	eq(F.check_name(sprintf('%64s', 'x')), null);
	eq(F.check_name(sprintf('%65s', 'x')), 'too-long');
	eq(F.check_name('a\nb'), 'bad-value');
	eq(F.check_name(7), 'bad-value');
});

test('add gives increasing ids that are never reused, refuses duplicates', () => {
	const st = F.load(null);

	eq(st, { next: 1, routers: [] });
	eq(F.add(st, { address: '192.168.1.2', name: ' Garage ' }, 100), { router: { id: 'r1', name: 'Garage', address: '192.168.1.2', added: 100 } });
	eq(F.add(st, { address: '10.20.0.1' }, 200).router, { id: 'r2', name: '', address: '10.20.0.1', added: 200 });
	eq(F.add(st, { address: '192.168.1.2' }).error.fields, { address: 'exists' });
	eq(F.add(st, { address: 'GARAGE.lan' }).router.address, 'garage.lan');
	eq(F.add(st, { address: 'garage.lan' }).error.fields, { address: 'exists' });
	// A different port is another router.
	eq(F.add(st, { address: '192.168.1.2:8080' }).router.id, 'r4');
	eq(F.add(st, { address: 'nope!' }).error, { kind: 'invalid', message: 'invalid address', fields: { address: 'bad-value' } });
	eq(F.add(st, { address: '10.0.0.9', name: 'a\tb' }).error.fields, { name: 'bad-value' });
	eq(F.remove(st, 'r4').router.id, 'r4');
	eq(F.add(st, { address: '10.0.0.9' }).router.id, 'r5', 'ids are not reused');
	eq(length(st.routers), 4);
});

test('at most 32 routers', () => {
	const st = F.load(null);

	for (let i = 1; i <= F.MAX_ROUTERS; i++)
		ok(F.add(st, { address: `10.0.0.${i}` }).router, `router ${i}`);
	eq(F.add(st, { address: '10.0.1.1' }).error.fields, { address: 'too-many' });
	eq(length(st.routers), 32);
});

test('rename and remove', () => {
	const st = F.load(null);

	F.add(st, { address: '192.168.1.2', name: 'Garage' });
	eq(F.rename(st, 'r1', 'Workshop').router.name, 'Workshop');
	eq(F.rename(st, 'r1', '').router.name, '', 'an empty name clears it');
	eq(F.rename(st, 'r1', sprintf('%65s', 'x')).error.fields, { name: 'too-long' });
	eq(F.rename(st, 'r9', 'x').error, { kind: 'not-found', message: 'router r9 not found', fields: { id: 'not-found' } });
	eq(F.rename(st, '', 'x').error.fields, { id: 'required' });
	eq(F.remove(st, 'r9').error.kind, 'not-found');
	eq(F.remove(st, 'r1').router.address, '192.168.1.2');
	eq(st.routers, []);
});

test('load: round trip, damaged files and bad entries', () => {
	const st = F.load(null);

	F.add(st, { address: '192.168.1.2', name: 'Garage' }, 5);
	F.add(st, { address: '[fd00::2]' }, 6);
	eq(F.load(F.dump(st)), st);

	eq(F.load('{not json'), { next: 1, routers: [] });
	eq(F.load('[]'), { next: 1, routers: [] });
	eq(F.load(sprintf('%J', { next: 2, routers: [
		{ id: 'r7', name: 'Ok', address: '10.0.0.7', added: 1 },
		{ id: 'r7', name: 'Same id', address: '10.0.0.8' },
		{ id: 'x1', address: '10.0.0.9' },
		{ id: 'r8', address: 'bad address' },
		{ id: 'r9', address: '10.0.0.7' },
		{ id: 'r10', name: 'a\nb', address: 'Cabin' },
		'junk',
	] })), { next: 11, routers: [
		{ id: 'r7', name: 'Ok', address: '10.0.0.7', added: 1 },
		{ id: 'r10', name: '', address: 'cabin', added: 0 },
	] });
});

done();
