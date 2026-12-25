// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// mDNS packets for the VM tests: names, and the records of an answer (query.uc, peer.uc).

'use strict';

function u16(n) {
	return chr((n >> 8) & 255, n & 255);
}

function encode(name) {
	let out = '';

	for (let l in split(name, '.'))
		if (length(l))
			out += chr(length(l)) + l;

	return out + chr(0);
}

function at16(b, o) {
	return (ord(b, o) << 8) | ord(b, o + 1);
}

/** The name at offset o (with compression pointers) → [name, offset after it]. */
function read_name(b, o) {
	let labels = [], end = null;

	for (let i = 0; i < 64 && o < length(b); i++) {
		const n = ord(b, o);

		if ((n & 0xC0) == 0xC0) {
			end ??= o + 2;
			o = ((n & 0x3F) << 8) | ord(b, o + 1);
			continue;
		}

		if (n == 0) {
			end ??= o + 1;
			break;
		}

		push(labels, substr(b, o + 1, n));
		o += 1 + n;
	}

	return [lc(join('.', labels)), end ?? o];
}

function records(b) {
	const out = [];
	let o = 12;

	if (length(b) < 12)
		return out;

	for (let i = 0; i < at16(b, 4); i++)
		o = read_name(b, o)[1] + 4;

	const n = at16(b, 6) + at16(b, 8) + at16(b, 10);

	for (let i = 0; i < n && o < length(b); i++) {
		const nm = read_name(b, o);
		o = nm[1];
		const type = at16(b, o), len = at16(b, o + 8);
		o += 10;

		if (type == 1 && len == 4)
			push(out, { name: nm[0], type: 'A', value: join('.', [ord(b, o), ord(b, o + 1), ord(b, o + 2), ord(b, o + 3)]) });
		else if (type == 33)
			push(out, { name: nm[0], type: 'SRV', value: at16(b, o + 4) });
		else if (type == 12)
			push(out, { name: nm[0], type: 'PTR', value: read_name(b, o)[0] });

		o += len;
	}

	return out;
}

export { u16, at16, encode, read_name, records };
