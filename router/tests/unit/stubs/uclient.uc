// Fake 'uclient' module for unit tests (firmware #252): a request is answered by
// global.FAKE.http(method, url, body, headers) → { status, body } (or { error: code }); the body
// is delivered in 4 KiB reads. Requests are logged in FAKE.requests.
'use strict';

function new_client(url, auth, cb) {
	let status = 0, data = '', pos = 0;
	const cl = {};

	cl.ssl_init = (o) => !global.FAKE.no_tls;
	cl.set_timeout = (ms) => true;
	cl.connect = () => true;
	cl.disconnect = () => { global.FAKE.loop = []; return true; };
	cl.free = () => true;
	cl.redirect = () => true;
	cl.status = () => ({ status });
	cl.get_headers = () => ({});
	cl.read = () => {
		if (pos >= length(data))
			return null;

		const c = substr(data, pos, 4096);

		pos += length(c);
		return c;
	};
	cl.request = (method, args) => {
		global.FAKE.requests ??= [];
		push(global.FAKE.requests, { method, url, body: args?.post_data, headers: args?.headers });

		const r = global.FAKE.http(method, url, args?.post_data, args?.headers) ?? { error: 4 };

		global.FAKE.loop ??= [];

		if (r.error != null) {
			push(global.FAKE.loop, () => cb.error(cb, r.error));
			return true;
		}

		status = r.status;
		data = r.body ?? '';
		push(global.FAKE.loop, () => cb.header_done(cb));
		push(global.FAKE.loop, () => cb.data_read(cb));
		push(global.FAKE.loop, () => cb.data_eof(cb));
		return true;
	};

	return cl;
}

export { new_client as new };
