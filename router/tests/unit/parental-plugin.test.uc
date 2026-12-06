// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Parental controls (#58): the rpcd plugin (router/ucode/orbo-parental.uc) against the fake rpcd
// with the real orbo.apply behind it (status, validation, every change staged through orbo.apply
// with a label), and the sync (router/libexec/orbo-parental) against fake files and nft (blocked
// MACs file, nft load, crontab lines written once, events on pause and resume).

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
// family (#263): pauseGroup / resumeGroup run the sync themselves.
global.system = (cmd) => { push(global.FAKE.system ??= [], cmd); return 0; };
global.time = () => global.FAKE.wall;

const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const TAB = '/etc/crontabs/root';
const DIR = '/tmp/orbo/parental';
const INCLUDE = '/usr/share/nftables.d/ruleset-post/90-orbo-parental.nft';
// Sunday 22 Nov 2026 13:02 UTC, 14:02 in Paris.
const SUN = 1795350000 + 42 * 60;

const PARENTAL = {
	kids: { '.type': 'group', name: 'Kids', mac: ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77'], filter: 'adult' },
	kids_school: { '.type': 'schedule', group: 'kids', name: 'School nights', day: ['sun', 'mon', 'tue', 'wed', 'thu'], start: '21:00', stop: '07:00' },
	kids_weekend: { '.type': 'schedule', group: 'kids', name: 'Weekends', day: ['fri', 'sat'], start: '23:00', stop: '08:00' },
};

function router() {
	const F = make();

	F.wall = SUN;
	F.dirs = {};
	F.committed = { orbo_parental: json(sprintf('%J', PARENTAL)) };
	F.uciconf = {
		orbo_parental: json(sprintf('%J', PARENTAL)),
		system: { cfg01e48a: { '.type': 'system', hostname: 'orbo', timezone: 'CET-1CEST,M3.5.0,M10.5.0/3' } },
	};
	F.files[TAB] = '* * * * * /usr/libexec/orbo-traffic sample\n';
	F.nft = [];
	F.popen = (cmd) => {
		if (cmd == `/usr/sbin/nft -f ${INCLUDE} 2>&1`) {
			push(F.nft, F.files[`${DIR}/blocked.nft`]);
			return F.nft_fails ? { out: 'Error: syntax error', rc: 1 } : { out: '', rc: 0 };
		}

		return { out: '', rc: 127 };
	};

	return F;
}

global.FAKE = router();
global.ORBO_PARENTAL_TEST = true;

const here = sourcepath(0, true);
const apply = loadfile(here + '/../../ucode/orbo-apply.uc')()['orbo.apply'];
const api = loadfile(here + '/../../ucode/orbo-parental.uc')()['orbo.parental'];
const syncer = loadfile(here + '/../../libexec/orbo-parental')();

function reset() {
	global.FAKE = router();
	global.FAKE.serve('orbo.apply', apply);
}

function invoke(obj, method, args, sid) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => {
			if (length(replies))
				die('Reply has already been sent');

			push(replies, { code: code ?? 0, data });
		},
		defer: () => 'deferred',
	};

	if (sid)
		req.args.ubus_rpc_session = sid;

	const ret = obj[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

const call = (method, args, sid) => invoke(api, method, args, sid);
const diff = () => invoke(apply, 'diff', {}, A).data.changes;

/** Commits the session's staged changes into the cursor's view, like keep + reload trigger. */
function commit() {
	const F = global.FAKE;
	let r = null;

	F.defer('uci', 'get', { config: 'orbo_parental', ubus_rpc_session: A }, (rc, data) => r = data);
	F.flush();

	const vals = {};

	for (let n, sec in r?.values ?? {}) {
		const c = { ...sec };

		for (let k in ['.name', '.index', '.anonymous'])
			delete c[k];

		vals[n] = c;
	}

	F.uciconf.orbo_parental = vals;
	F.committed.orbo_parental = json(sprintf('%J', vals));
	F.delta = {};
}

test('signature', () => {
	eq(sort(keys(api)), ['deleteGroup', 'deleteSchedule', 'pause', 'pauseGroup', 'resume', 'resumeGroup', 'setGroup', 'setSchedule', 'status']);
	eq(api.pauseGroup.args, { group: '', minutes: 0 });
	eq(api.resumeGroup.args, { group: '' });
	eq(api.pause.args, { group: '', mac: '', minutes: 0, label: '' });
	eq(api.resume.args, { group: '', mac: '', label: '' });
});

test('status: groups, schedules and state in the router time zone', () => {
	reset();

	const s = call('status', {}).data;

	eq(s.timezone, 'CET-1CEST,M3.5.0,M10.5.0/3');
	eq(s.now, SUN);
	eq(s.groups[0].id, 'kids');
	eq(s.groups[0].dns_tag, 'orbo_parental_kids');
	eq(s.groups[0].state, { blocked: false, next_pause: SUN - 2 * 60 - 13 * 3600 + 20 * 3600 }, 'next pause 21:00 Paris = 20:00 UTC');
	eq(map(s.groups[0].schedules, (x) => x.id), ['kids_school', 'kids_weekend']);
	eq(s.blocked, []);
	eq(s.cron, 0, 'no sync ran yet');
	eq(s.dns, [{ group: 'kids', tag: 'orbo_parental_kids', filter: 'adult', macs: ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77'] }]);
});

test('changes need a session and valid input; nothing staged on error', () => {
	reset();

	eq(call('pause', { group: 'kids' }).data.error.fields, { ubus_rpc_session: 'required' });

	let r = call('setGroup', { group: { name: '', macs: ['nope'] } }, A);

	eq(r.code, 2);
	eq(r.data.error.fields, { 'group.name': 'required', 'group.macs.0': 'bad-value' });
	eq(call('setGroup', {}, A).data.error.fields, { group: 'required' });
	eq(call('pause', {}, A).data.error.fields, { group: 'required' });
	eq(call('pause', { group: 'kids', minutes: 'soon' }, A).data.error.fields, { minutes: 'out-of-range' });
	eq(call('pause', { group: 'ghosts' }, A).data.error.fields, { group: 'not-found' });
	eq(call('setSchedule', { schedule: { group: 'ghosts', name: 'x', days: ['mon'], start: '01:00', stop: '02:00' } }, A).data.error.fields,
		{ 'schedule.group': 'not-found' });
	eq(call('deleteGroup', { id: 'kids_school' }, A).data.error.fields, { id: 'not-found' });
	eq(global.FAKE.delta, {}, 'nothing staged');
});

test('pause for an hour: staged through orbo.apply with a label', () => {
	reset();

	const r = call('pause', { group: 'kids', minutes: 60 }, A);

	eq(r.code, 0);
	eq(r.data.state, 'staged');
	ok('orbo.apply.stage' in global.FAKE.log);

	const d = diff();

	eq(uniq(map(d, (c) => c.config)), ['orbo_parental']);
	eq(uniq(map(d, (c) => c.label)), ['Pause Kids']);
	eq(call('status', {}).data.groups[0].paused, false, 'status shows what is enforced (committed)');
});

test('group, schedule and device changes', () => {
	reset();

	eq(call('setGroup', { group: { name: 'Teens', macs: ['aa:bb:cc:dd:ee:ff'] } }, A).data.state, 'staged');
	eq(call('setSchedule', { schedule: { group: 'teens', name: 'Late nights', days: ['fri'], start: '23:30', stop: '01:00' } }, A).data.state, 'staged');
	eq(call('pause', { mac: '60:d2:62:7a:13:c4' }, A).data.state, 'staged');
	eq(call('deleteSchedule', { id: 'kids_weekend' }, A).data.state, 'staged');

	commit();

	const s = call('status', {}).data;

	eq(map(s.groups, (g) => g.id), ['kids', 'teens']);
	eq(s.groups[1].schedules[0], { id: 'teens_late_nights', group: 'teens', name: 'Late nights', enabled: true, days: ['fri'], start: '23:30', stop: '01:00' });
	eq(map(s.groups[0].schedules, (x) => x.id), ['kids_school']);
	eq(s.devices, [{ mac: '60:D2:62:7A:13:C4', paused: true, groups: [], state: { blocked: true, reason: 'pause' } }]);
	eq(s.blocked, ['60:D2:62:7A:13:C4']);

	eq(call('resume', { mac: '60:D2:62:7A:13:C4' }, A).data.state, 'staged');
	eq(call('resume', { mac: '00:00:00:00:00:09' }, A).data.state, 'staged', 'nothing new to stage: orbo.apply status');
	eq(call('deleteGroup', { id: 'teens' }, A).data.state, 'staged');
	commit();
	eq(map(call('status', {}).data.groups, (g) => g.id), ['kids']);
	eq(call('status', {}).data.devices, []);
});

/* ── sync ──────────────────────────────────────────────────────────── */

/** Events written by the last sync (the fake fs does not append: each write replaces the log). */
function events() {
	const out = [];

	for (let l in split(global.FAKE.files['/tmp/orbo/events/log'] ?? '', '\n'))
		if (length(l))
			push(out, json(l));

	delete global.FAKE.files['/tmp/orbo/events/log'];

	return map(out, (e) => [e.key, e.params.name]);
}

test('sync: nft elements, cron lines once, baseline without events', () => {
	reset();

	eq(syncer.sync(), 0);
	eq(global.FAKE.nft, ['# nothing blocked\n'], 'loaded the include once');
	eq(global.FAKE.files[TAB], '* * * * * /usr/libexec/orbo-traffic sample\n' +
		'0 21 * * 0,1,2,3,4 /usr/libexec/orbo-parental sync\n' +
		'0 23 * * 5,6 /usr/libexec/orbo-parental sync\n' +
		'0 7 * * 1,2,3,4,5 /usr/libexec/orbo-parental sync\n' +
		'0 8 * * 0,6 /usr/libexec/orbo-parental sync\n',
		'local times (crond runs in the router time zone)');
	ok(global.FAKE.files['/etc/crontabs/cron.update'] == 'root\n', 'crond told to re-read');
	eq(events(), [], 'first run: baseline only');
	eq(call('status', {}).data.cron, 4);
	eq(call('status', {}).data.synced_at, SUN);
	eq(global.FAKE.dirs[`${DIR}/lock`], null, 'lock released');

	delete global.FAKE.files['/etc/crontabs/cron.update'];
	eq(syncer.sync(), 0);
	eq(global.FAKE.files['/etc/crontabs/cron.update'], null, 'crontab unchanged: not touched');
});

test('sync: pause, schedule and expiry produce nft sets and events', () => {
	reset();
	syncer.sync();

	global.FAKE.uciconf.orbo_parental.kids.paused = '1';
	global.FAKE.uciconf.orbo_parental.kids.pause_until = `${SUN + 3600}`;
	eq(syncer.sync(), 0);
	eq(events(), [['events.parental.paused', 'Kids']]);
	eq(global.FAKE.nft[-1], 'add element inet orbo_parental blocked { 3c:22:fb:90:11:ae, 54:e1:ad:6f:03:77 }\n');
	ok(index(global.FAKE.files[TAB], '3 14 22 11 * /usr/libexec/orbo-parental sync') < 0, 'no: 14:02 UTC + 1 h is 15:02 Paris');
	ok(index(global.FAKE.files[TAB], '2 15 22 11 * /usr/libexec/orbo-parental sync') >= 0, 'the pause end, local time');

	global.FAKE.wall = SUN + 3600;
	eq(syncer.sync(), 0);
	eq(global.FAKE.nft[-1], '# nothing blocked\n', 'expired');
	eq(events(), [['events.parental.resumed', 'Kids']]);
	ok(index(global.FAKE.files[TAB], '2 15 22 11 *') < 0, 'expiry line gone');

	global.FAKE.wall = SUN + 7 * 3600;	// 21:02 Paris
	syncer.sync();
	eq(events(), [['events.parental.schedule-start', 'Kids']]);
	eq(global.FAKE.nft[-1], 'add element inet orbo_parental blocked { 3c:22:fb:90:11:ae, 54:e1:ad:6f:03:77 }\n');
});

/* ── family accounts (#263) ─────────────────────────────────────────── */

test('pauseGroup: written and committed at once (orbo_parental only), synced, no session needed', () => {
	reset();

	const r = call('pauseGroup', { group: 'kids', minutes: 60 });

	eq(r.code, 0);
	eq(r.data.groups[0].paused, true, 'the reply is the new status');
	eq(r.data.groups[0].pause_until, SUN + 3600);
	eq(r.data.groups[0].state.blocked, true);
	eq(global.FAKE.uciconf.orbo_parental.kids.paused, '1');
	eq(global.FAKE.uciconf.orbo_parental.kids.pause_until, `${SUN + 3600}`);
	eq(global.FAKE.commits, ['orbo_parental']);
	eq(global.FAKE.system, ['/usr/libexec/orbo-parental sync </dev/null >/dev/null 2>&1']);
	eq(global.FAKE.delta, {}, 'nothing staged');
	ok(!('orbo.apply.stage' in global.FAKE.log), 'not through safe apply');

	// Until resumed: the end time goes away.
	eq(call('pauseGroup', { group: 'kids' }).data.groups[0].paused, true);
	eq(global.FAKE.uciconf.orbo_parental.kids.pause_until, null);
});

test('resumeGroup: unpaused at once', () => {
	reset();
	global.FAKE.uciconf.orbo_parental.kids.paused = '1';
	global.FAKE.uciconf.orbo_parental.kids.pause_until = `${SUN + 600}`;

	const r = call('resumeGroup', { group: 'kids' });

	eq(r.code, 0);
	eq(r.data.groups[0].paused, false);
	eq(global.FAKE.uciconf.orbo_parental.kids.paused, '0');
	eq(global.FAKE.uciconf.orbo_parental.kids.pause_until, null);
	eq(global.FAKE.commits, ['orbo_parental']);
});

test('pauseGroup / resumeGroup: groups only, validated, nothing written on error', () => {
	reset();

	eq(call('pauseGroup', {}).data.error.fields, { group: 'required' });
	eq(call('pauseGroup', { group: '' }).data.error.fields, { group: 'required' });
	eq(call('pauseGroup', { group: 'Kids!' }).data.error.fields, { group: 'bad-name' });
	eq(call('pauseGroup', { group: 'ghosts' }).data.error.fields, { group: 'not-found' });
	eq(call('pauseGroup', { group: 'kids', minutes: 99999 }).data.error.fields, { minutes: 'out-of-range' });
	eq(call('pauseGroup', { group: 'kids', minutes: -5 }).data.error.fields, { minutes: 'out-of-range' });
	eq(call('resumeGroup', { group: 'kids_school' }).data.error.fields, { group: 'not-found' }, 'a schedule is not a group');
	eq(call('pauseGroup', { mac: '3C:22:FB:90:11:AE' }).data.error.fields, { group: 'required' }, 'no single devices');
	eq(global.FAKE.commits, null);
	eq(global.FAKE.system, null);
});

test('pauseGroup: refused while a change set waits for Keep (its rollback would undo it)', () => {
	reset();
	global.FAKE.apply_sid = A;

	const r = call('pauseGroup', { group: 'kids' });

	eq(r.code, 9);
	eq(r.data.error.kind, 'conflict');
	eq(global.FAKE.uciconf.orbo_parental.kids.paused, null);
	eq(global.FAKE.commits, null);
});

test('sync: a failing nft load is reported in status', () => {
	reset();
	global.FAKE.nft_fails = true;
	eq(syncer.sync(), 1);
	eq(call('status', {}).data.error, 'Error: syntax error');
});

done();
