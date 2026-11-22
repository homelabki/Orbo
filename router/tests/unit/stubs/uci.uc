// Fake 'uci' module for unit tests: reads global.FAKE.uciconf ({ config: { section: { '.type', options } } }).
// get_all() returns the committed sections with '.name' added, like the real cursor.
'use strict';

function cursor() {
	return {
		get: (config, section, option) => {
			const s = global.FAKE.uciconf[config]?.[section];

			if (!s)
				return null;

			return option == null ? s['.type'] : s[option];
		},
		get_all: (config, section) => {
			const c = global.FAKE.uciconf[config];

			if (!c)
				return null;

			const out = {};

			for (let name, s in c)
				out[name] = { ...s, '.name': name };

			return section == null ? out : out[section];
		},
	};
}

export { cursor };
