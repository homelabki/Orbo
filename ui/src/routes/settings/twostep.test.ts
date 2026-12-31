// Two-step sign-in (#395): the card (honest text, QR code, recovery codes shown once), the sign-in's second
// step, and the mock's refusals before the code, like rpcd's.
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '$api';
import { access, clearAccess, needsCode } from '$lib/access.svelte';
import { boot, session } from '$lib/session.svelte';
import { backend, resetDemo } from '../../mock/backend';
import Login from '../login/Login.svelte';
import AccountsCard from './AccountsCard.svelte';
import TwoStepCard from './TwoStepCard.svelte';

const type = (label: string | RegExp, value: string) =>
  fireEvent.input(screen.getByLabelText(label), { target: { value } });
const click = (name: string | RegExp) => fireEvent.click(screen.getByRole('button', { name }));

beforeEach(async () => {
  localStorage.clear();
  sessionStorage.clear();
  resetDemo();
  session.phase = 'login';
  await backend.session.login('root', 'demo');
});
afterEach(async () => {
  cleanup();
  await backend.session.logout();
  clearAccess();
  access.username = 'root';
});

describe('TwoStepCard', () => {
  it('says what is not covered, shows the QR code, then the recovery codes once', async () => {
    render(TwoStepCard);
    expect(await screen.findByText(/LuCI and SSH still open with the password alone/)).toBeTruthy();
    await waitFor(() =>
      expect(screen.getByRole('button', { name: 'Turn on' })).toHaveProperty('disabled', false),
    );
    await click('Turn on');
    const dialog = await screen.findByRole('dialog', { name: 'Turn on two-step sign-in' });
    expect(within(dialog).getByRole('img', { name: 'QR code for your authenticator app' })).toBeTruthy();
    expect(within(dialog).getByText('LuCI and SSH are not covered')).toBeTruthy();
    expect(within(dialog).getByText('/usr/libexec/orbo-twostep off root')).toBeTruthy();
    expect(screen.getByTestId('twostep-secret').textContent).toMatch(/^([A-Z2-7]{4} ){7}[A-Z2-7]{4}$/);

    await type('6-digit code', '000000');
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Turn on' }));
    expect(await screen.findByText('This code is not right.')).toBeTruthy();
    expect(unwrap(await backend.twostep.status()).on).toBe(false);

    await type('6-digit code', '123 456');
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Turn on' }));
    const list = await screen.findByRole('list', { name: 'Your recovery codes' });
    expect(within(list).getAllByRole('listitem')).toHaveLength(10);
    await click('I saved them');
    expect(await screen.findByText(/Unused recovery codes: 10/)).toBeTruthy();
    expect(screen.queryByRole('list', { name: 'Your recovery codes' })).toBeNull();
  });

  it('needs a code to turn it off', async () => {
    unwrap(await backend.twostep.confirm('123456'));
    render(TwoStepCard);
    await click(await screen.findByRole('button', { name: 'Turn off' }).then(() => 'Turn off'));
    const dialog = await screen.findByRole('dialog', { name: 'Turn off two-step sign-in?' });
    await type('6-digit code or recovery code', '123456');
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Turn off' }));
    expect(await screen.findByText(/already used/)).toBeTruthy();
    await type('6-digit code or recovery code', '222222');
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Turn off' }));
    await waitFor(async () => expect(unwrap(await backend.twostep.status()).on).toBe(false));
  });
});

describe('signing in with the second step', () => {
  beforeEach(async () => {
    unwrap(await backend.twostep.confirm('123456'));
    await backend.session.logout();
  });

  it('gives the password alone nothing but the code to check', async () => {
    await backend.session.login('root', 'demo');
    expect(needsCode(unwrap(await backend.session.acl()))).toBe(true);
    for (const r of [
      await backend.clients.list(),
      await backend.system.board(),
      await backend.twostep.status(),
    ])
      expect(!r.ok && r.error.kind).toBe('permission-denied');
    expect(unwrap(await backend.twostep.challenge()).required).toBe(true);
    unwrap(await backend.twostep.verify('654321'));
    expect((await backend.clients.list()).ok).toBe(true);
  });

  it('asks for the code in the sign-in card, and takes a recovery code', async () => {
    const codes = await (async () => {
      await backend.session.login('root', 'demo');
      unwrap(await backend.twostep.verify('654321'));
      const c = unwrap(await backend.twostep.newCodes('765432')).codes;
      await backend.session.logout();
      return c;
    })();
    render(Login);
    await type('Password', 'demo');
    await click('Sign in');
    expect(await screen.findByLabelText('6-digit code')).toBeTruthy();
    expect(session.phase).toBe('code');
    await type('6-digit code', '000000');
    await click('Sign in');
    expect(await screen.findByText('This code is not right.')).toBeTruthy();
    await click('Use a recovery code');
    expect(screen.getByText('/usr/libexec/orbo-twostep off root')).toBeTruthy();
    await type('Recovery code', codes[0]!.toUpperCase());
    await click('Sign in');
    await waitFor(() => expect(session.phase).toBe('app'));
  });

  it('comes back to the code after a reload, and leaves for the password', async () => {
    await backend.session.login('root', 'demo');
    await boot(backend);
    expect(session.phase).toBe('code');
    render(Login);
    await click('Back to the password');
    await waitFor(() => expect(session.phase).toBe('login'));
  });

  it('says how long to wait after several wrong codes', async () => {
    await backend.session.login('root', 'demo');
    for (let i = 0; i < 5; i++) await backend.twostep.verify('000000');
    const r = await backend.twostep.verify('654321');
    expect(!r.ok && r.error.fields?.code).toBe('wait');
    session.phase = 'code';
    render(Login);
    await type('6-digit code', '654321');
    await click('Sign in');
    expect(await screen.findByText(/Too many wrong codes: wait \d+ seconds/)).toBeTruthy();
  });

  it('lets an admin turn it off for another account', async () => {
    await backend.session.login('viewer', 'harbor-view-7319');
    unwrap(await backend.twostep.confirm('123456'));
    const own = await backend.twostep.reset('root');
    expect(!own.ok && own.error.kind).toBe('permission-denied');
    await backend.session.login('root', 'demo');
    unwrap(await backend.twostep.verify('654321'));
    render(AccountsCard);
    await click(
      await screen.findByRole('button', { name: 'Turn off two-step' }).then(() => 'Turn off two-step'),
    );
    await click('Turn off');
    await waitFor(async () =>
      expect(unwrap(await backend.accounts.list()).find((a) => a.username === 'viewer')?.twostep).toBe(false),
    );
  });
});
