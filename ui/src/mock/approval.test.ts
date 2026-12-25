// Device approval (#358): `orbo.approval` in the mock, and the helpers of its cards.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import type { ApprovalStatus, Client } from '../api/types';
import { failing, stagedApproval, waitingOf } from '../routes/clients/approval';
import { modeOf } from './approval';
import { createMockBackend } from './backend';
import { manualClock } from './clock';

const IPAD = '3C:22:FB:90:11:AE';
let b = createMockBackend({ clock: manualClock() });

async function turn(on: boolean) {
  unwrap(await b.approval.setEnabled(on));
  unwrap(await b.apply.apply());
  unwrap(await b.apply.keep());
}

beforeEach(async () => {
  b = createMockBackend({ clock: manualClock() });
  unwrap(await b.session.login('root', 'anything'));
});

describe('orbo.approval', () => {
  it('is off by default and staged; everything known is approved when it is turned on', async () => {
    expect(unwrap(await b.approval.status())).toMatchObject({ enabled: false, active: false });
    expect(await b.approval.approve(IPAD)).toMatchObject({ ok: false, error: { kind: 'conflict' } });
    unwrap(await b.approval.setEnabled(true));
    expect(stagedApproval(unwrap(await b.apply.diff()))).toBe(true);
    expect(unwrap(await b.approval.status()).enabled).toBe(false);
    unwrap(await b.apply.discard());
    await turn(true);
    const all = unwrap(await b.clients.list());
    expect(unwrap(await b.approval.status())).toMatchObject({ active: true, approved: all.length });
    expect(waitingOf(all)).toEqual([]);
  });

  it('takes an approval back and gives it again', async () => {
    await turn(true);
    unwrap(await b.approval.revoke(IPAD));
    expect(waitingOf(unwrap(await b.clients.list())).map((c) => c.mac)).toEqual([IPAD]);
    expect(unwrap(await b.clients.get(IPAD)).waiting).toBe(true);
    unwrap(await b.approval.approve(IPAD.toLowerCase()));
    expect(waitingOf(unwrap(await b.clients.list()))).toEqual([]);
    expect(await b.approval.approve('nope')).toMatchObject({ error: { fields: { mac: 'bad-value' } } });
    await turn(false);
    expect(unwrap(await b.approval.status())).toMatchObject({ enabled: false, active: false, approved: 0 });
  });

  it('is not offered where the router does not route', () => {
    const sec = (x: object) => ({ x: { '.type': 'x', '.name': 'x', ...x } }) as never;
    expect(modeOf({})).toBeUndefined();
    expect(modeOf({ orbo: { mesh: { role: 'ap' } } as never })).toBe('ap');
    expect(modeOf({ network: sec({ proto: 'relay' }) })).toBe('bridge');
  });
});

describe('cards', () => {
  it('warns only when approval is on, not enforced, and something can be done', () => {
    const s = (x: object) => ({ enabled: true, active: false, ...x }) as ApprovalStatus;
    expect(failing(undefined)).toBeUndefined();
    expect(failing(s({ reason: 'list' }))).toBe('list');
    expect(failing(s({ reason: 'networks' }))).toBeUndefined();
    expect(failing(s({ reason: 'nft', enabled: false }))).toBeUndefined();
    expect(failing(s({ active: true }))).toBeUndefined();
  });

  it('lists connected waiting devices only', () => {
    const c = (x: object) => x as Client;
    expect(waitingOf([c({ waiting: true, online: false }), c({ online: true })])).toEqual([]);
    expect(stagedApproval([])).toBeUndefined();
  });
});
