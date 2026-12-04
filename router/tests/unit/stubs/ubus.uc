// Fake 'ubus' module for unit tests: forwards to the fake rpcd in global.FAKE (fakerpcd.uc).
'use strict';

function connect(socket, timeout) {
	return {
		call: (object, method, args) => global.FAKE.call(object, method, args),
		defer: (object, method, args, cb, datacb) => global.FAKE.defer(object, method, args, cb, datacb),
	};
}

export { connect };
