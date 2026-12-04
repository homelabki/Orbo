// Fake 'uci' module for unit tests: reads global.FAKE.uciconf ({ config: { section: { '.type', options } } }).
'use strict';

function cursor(dir) {
	// backups (#255): FAKE.uci_dir(dir) gives the configs of another directory (cursor(dir, delta)).
	const conf = () => (dir != null && global.FAKE.uci_dir) ? global.FAKE.uci_dir(dir) : global.FAKE.uciconf;

	return {
		get: (config, section, option) => {
			const s = conf()[config]?.[section];

			if (!s)
				return null;

			return option == null ? s['.type'] : s[option];
		},

		// traffic (#41), wizard (#35): reads (copies) and direct writes; `commit` is logged.
		get_all: (config, section) => {
			const c = conf()[config];

			if (c == null)
				return null;

			return json(sprintf('%J', section == null ? c : c[section]));
		},

		foreach: (config, type_, fn) => {
			for (let name, s in conf()[config] ?? {})
				if (type_ == null || s['.type'] == type_)
					fn({ '.name': name, ...json(sprintf('%J', s)) });

			return true;
		},

		set: (config, section, option, value) => {
			const c = conf()[config] ??= {};

			if (value == null)
				c[section] ??= { '.type': option };
			else if (c[section])
				c[section][option] = value;
			else
				return false;

			return true;
		},

		// accounts (#257): an option, or the whole section without one.
		delete: (config, section, option) => {
			const c = conf()[config];

			if (!c?.[section])
				return false;

			if (option == null)
				delete c[section];
			else
				delete c[section][option];

			return true;
		},

		commit: (config) => {
			global.FAKE.commits ??= [];
			push(global.FAKE.commits, config);
			return true;
		},
	};
}

export { cursor };
