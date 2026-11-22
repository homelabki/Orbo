// Fake 'uci' module for unit tests: reads global.FAKE.uciconf ({ config: { section: { '.type', options } } }).
'use strict';

function cursor() {
	return {
		get: (config, section, option) => {
			const s = global.FAKE.uciconf[config]?.[section];

			if (!s)
				return null;

			return option == null ? s['.type'] : s[option];
		},
	};
}

export { cursor };
