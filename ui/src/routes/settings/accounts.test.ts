// accounts (#257): the card's rules (root, self, last admin), the session grants the UI reads, the mock's
// accounts and its read-only refusals (like rpcd), and the Accounts card for an admin and a read-only user.
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { unwrap, type Account } from '$api';
import { access, can, canUseOrbo, canWrite, clearAccess, family, readOnly, setAcl } from '$lib/access.svelte';
import Button from '$lib/components/Button.svelte';
import Switch from '$lib/components/Switch.svelte';
import { backend, resetDemo } from '../../mock/backend';
import AccountsCard from './AccountsCard.svelte';
import { adminsAfter, removeBlock, roleBlock, sorted, usernameIssue } from './accounts';

const acct = (username: string, role: Account['role'], extra: Partial<Account> = {}): Account => ({
  username,
  role,
  root: username === 'root',
  password: 'hash',
  read: ['*'],
  write: role === 'admin' ? ['*'] : [],
  ...extra,
});

describe('accounts model', () => {
  const list = [acct('root', 'admin'), acct('alice', 'admin'), acct('viewer', 'readonly')];

  it('checks names', () => {
    expect(usernameIssue('', list)).toBe('required');
    expect(usernameIssue('a b', list)).toBe('bad-name');
    expect(usernameIssue('-x', list)).toBe('bad-name');
    expect(usernameIssue('alice', list)).toBe('exists');
    expect(usernameIssue('kid.room-2', list)).toBeNull();
  });

  it('never root, never yourself, never the last admin', () => {
    expect(removeBlock(list[0]!, list, 'alice')).toBe('root');
    expect(removeBlock(list[1]!, list, 'alice')).toBe('self');
    expect(removeBlock(list[1]!, list, 'root')).toBeNull();
    expect(roleBlock(list[1]!, 'readonly', list, 'alice')).toBe('self');
    expect(roleBlock(list[1]!, 'admin', list, 'alice')).toBeNull();
    // root edited by hand into read-only: alice is the only admin left.
    const odd = [acct('root', 'readonly'), acct('alice', 'admin')];
    expect(adminsAfter(odd, 'alice', null)).toBe(0);
    expect(removeBlock(odd[1]!, odd, 'root')).toBe('last-admin');
    expect(roleBlock(odd[1]!, 'readonly', odd, 'root')).toBe('last-admin');
    // An admin without a password does not count.
    expect(adminsAfter([acct('root', 'admin', { password: 'none' })], 'x', null)).toBe(0);
  });

  it('sorts root, admins, read-only, family, custom', () => {
    const l = [
      acct('zed', 'custom'),
      acct('kid', 'family'),
      acct('bob', 'readonly'),
      acct('amy', 'admin'),
      acct('root', 'admin'),
    ];
    expect(sorted(l).map((a) => a.username)).toEqual(['root', 'amy', 'bob', 'kid', 'zed']);
  });
});

describe('session grants', () => {
  afterEach(clearAccess);

  it('unknown grants allow everything', () => {
    expect([canWrite(), readOnly(), can('orbo.apply', 'stage')]).toEqual([true, false, true]);
  });

  it('reads rpcd patterns', () => {
    setAcl({ 'access-group': { orbo: ['read'] }, ubus: { 'orbo.*': ['list', 'status'], session: ['*'] } });
    expect(readOnly()).toBe(true);
    expect(can('orbo.accounts', 'list')).toBe(true);
    expect(can('orbo.accounts', 'add')).toBe(false);
    expect(can('session', 'access')).toBe(true);
    expect(canUseOrbo({ 'access-group': { 'luci-base': ['read'] } })).toBe(false);
    expect(canUseOrbo({ 'access-group': { orbo: ['read', 'write'] } })).toBe(true);
  });

  it('tells a family account (#263) from the others', () => {
    const fam = { 'access-group': { 'orbo-family': ['read', 'write'] } };
    expect(canUseOrbo(fam)).toBe(true);
    expect(family(fam)).toBe(true);
    // Admins and read-only accounts match the family group too ('*'), but they have Orbo's.
    expect(family({ 'access-group': { orbo: ['read', 'write'], 'orbo-family': ['read', 'write'] } })).toBe(
      false,
    );
    expect(family({ 'access-group': { orbo: ['read'], 'orbo-family': ['read'] } })).toBe(false);
    expect(family({ 'access-group': { 'orbo-family': ['read'] } })).toBe(false);
    expect(family(null)).toBe(false);
  });

  it('read-only disables primary buttons and switches, not the others', () => {
    setAcl({ 'access-group': { orbo: ['read'] } });
    render(Button, { props: { variant: 'primary', children: undefined, 'aria-label': 'Save' } });
    render(Button, { props: { variant: 'primary', readonlyOk: true, 'aria-label': 'Done' } });
    render(Button, { props: { variant: 'secondary', 'aria-label': 'Details' } });
    render(Switch, { props: { 'aria-label': 'Wi-Fi' } });
    expect(screen.getByRole('button', { name: 'Save' })).toHaveProperty('disabled', true);
    expect(screen.getByRole('button', { name: 'Done' })).toHaveProperty('disabled', false);
    expect(screen.getByRole('button', { name: 'Details' })).toHaveProperty('disabled', false);
    expect(screen.getByRole('switch', { name: 'Wi-Fi' })).toHaveProperty('disabled', true);
    cleanup();
  });
});

describe('accounts (mock)', () => {
  beforeEach(() => resetDemo());

  it('lists root and the demo read-only account; adds, edits, removes', async () => {
    await backend.session.login('root', 'demo');
    expect(unwrap(await backend.accounts.list()).map((a) => `${a.username}:${a.role}`)).toEqual([
      'root:admin',
      'viewer:readonly',
      'family:family',
    ]);
    const bad = await backend.accounts.add({ username: 'a b', password: 'short', role: 'admin' });
    expect(!bad.ok && bad.error.fields).toEqual({ username: 'bad-name', password: 'too-short' });
    const taken = await backend.accounts.add({
      username: 'root',
      password: 'copper-lantern-42',
      role: 'admin',
    });
    expect(!taken.ok && taken.error.fields).toEqual({ username: 'exists' });
    unwrap(await backend.accounts.add({ username: 'alice', password: 'copper-lantern-42', role: 'admin' }));
    const root = await backend.accounts.update('root', { role: 'readonly' });
    expect(!root.ok && root.error.fields).toEqual({ username: 'not-allowed' });
    const l = unwrap(await backend.accounts.update('alice', { role: 'readonly' }));
    expect(l.find((a) => a.username === 'alice')?.write).toEqual([]);
    const f = unwrap(await backend.accounts.update('alice', { role: 'family' })).find(
      (a) => a.username === 'alice',
    );
    expect([f?.role, f?.read, f?.write]).toEqual(['family', ['orbo-family'], ['orbo-family']]);
    expect(unwrap(await backend.accounts.remove('alice')).map((a) => a.username)).toEqual([
      'root',
      'viewer',
      'family',
    ]);
  });

  it('a family session (#263) pauses and resumes a group at once, and nothing else', async () => {
    unwrap(await backend.session.login('family', 'harbor-kids-7319'));
    const acl = unwrap(await backend.session.acl());
    expect(family(acl)).toBe(true);
    expect(unwrap(await backend.session.resume())).toBe(true);
    expect((await backend.system.board()).ok).toBe(true);
    expect(unwrap(await backend.parental.status()).groups[0]?.paused).toBe(false);
    const p = unwrap(await backend.parental.pauseGroup('kids', 60));
    expect([p.groups[0]?.paused, p.groups[0]?.state.blocked, p.groups[0]?.state.reason]).toEqual([
      true,
      true,
      'pause',
    ]);
    expect(unwrap(await backend.parental.resumeGroup('kids')).groups[0]?.paused).toBe(false);
    const bad = await backend.parental.pauseGroup('ghosts');
    expect(!bad.ok && bad.error.fields).toEqual({ group: 'not-found' });
    for (const r of [
      await backend.parental.pause({ group: 'kids' }),
      await backend.apply.apply(),
      await backend.apply.keep(),
      await backend.apply.status(),
      await backend.uci.get('orbo_parental'),
      await backend.accounts.list(),
      await backend.system.reboot(),
    ]) {
      expect(!r.ok && [r.error.kind, r.error.code]).toEqual(['permission-denied', -32002]);
    }
  });

  it('pauseGroup waits while a change set waits for Keep', async () => {
    unwrap(await backend.session.login('root', 'demo'));
    expect(backend.demo.applyFromOtherSession()).toBe(true);
    const r = await backend.parental.pauseGroup('kids');
    expect(!r.ok && r.error.kind).toBe('conflict');
  });

  it('a read-only session reads, and gets access denied on writes', async () => {
    const s = unwrap(await backend.session.login('viewer', 'harbor-view-7319'));
    expect(s.acls?.['access-group']?.orbo).toEqual(['read']);
    expect(unwrap(await backend.session.acl())['access-group']?.orbo).toEqual(['read']);
    expect((await backend.accounts.list()).ok).toBe(true);
    expect((await backend.admin.status()).ok).toBe(true);
    for (const r of [
      await backend.accounts.add({ username: 'x1', password: 'copper-lantern-42', role: 'admin' }),
      await backend.admin.setPassword('copper-lantern-42'),
      await backend.system.reboot(),
    ]) {
      expect(!r.ok && [r.error.kind, r.error.code]).toEqual(['permission-denied', -32002]);
    }
    expect((await backend.session.login('viewer', 'wrong-password')).ok).toBe(false);
  });
});

describe('Accounts card', () => {
  beforeEach(async () => {
    resetDemo();
    clearAccess();
  });
  afterEach(() => {
    cleanup();
    clearAccess();
  });

  it('an admin adds a read-only account', async () => {
    await backend.session.login('root', 'demo');
    access.username = 'root';
    render(AccountsCard);
    const row = await screen.findByText('viewer');
    expect(within(row.closest('li')!).getByText('Read-only')).toBeTruthy();
    const root = screen.getByText('root').closest('li')!;
    expect(within(root).queryByRole('button', { name: 'Remove' })).toBeNull();
    await fireEvent.click(screen.getByRole('button', { name: 'Add account' }));
    const dialog = await screen.findByRole('dialog');
    await fireEvent.input(within(dialog).getByLabelText('User name'), { target: { value: 'maya' } });
    await fireEvent.input(within(dialog).getByLabelText('New password'), {
      target: { value: 'copper-lantern-42' },
    });
    await fireEvent.input(within(dialog).getByLabelText('Type it again'), {
      target: { value: 'copper-lantern-42' },
    });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Add account' }));
    await waitFor(() => expect(screen.getByText('maya')).toBeTruthy());
    const list = unwrap(await backend.accounts.list());
    expect(list.find((a) => a.username === 'maya')?.role).toBe('readonly');
  });

  it('an admin makes an account a family one (#263)', async () => {
    await backend.session.login('root', 'demo');
    access.username = 'root';
    render(AccountsCard);
    const row = (await screen.findByText('viewer')).closest('li')!;
    await fireEvent.click(within(row).getByRole('button', { name: 'Edit' }));
    const dialog = await screen.findByRole('dialog');
    await fireEvent.click(within(dialog).getByRole('radio', { name: 'Family' }));
    expect(within(dialog).getByText('Can only pause and resume the parental control groups.')).toBeTruthy();
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    await waitFor(async () =>
      expect(unwrap(await backend.accounts.list()).find((a) => a.username === 'viewer')?.role).toBe('family'),
    );
  });

  it('a read-only account sees the list but no Add, Edit or Remove', async () => {
    unwrap(await backend.session.login('viewer', 'harbor-view-7319'));
    setAcl(unwrap(await backend.session.acl()));
    access.username = 'viewer';
    render(AccountsCard);
    const row = await screen.findByText('viewer');
    expect(within(row.closest('li')!).getByText('You')).toBeTruthy();
    expect(screen.queryByRole('button', { name: 'Add account' })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Edit' })).toBeNull();
  });
});
