import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend, resetDemo } from '../../mock/backend';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  await apply.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const staged = async () => unwrap(await backend.apply.diff());

describe('DNS screen', () => {
  it('shows the headline, the counters, providers, lists, lookups and the allowlist', async () => {
    render(Page);
    expect(
      await screen.findByRole('heading', { name: 'Ads and trackers are being filtered for every device.' }),
    ).toBeTruthy();
    expect(
      screen.getByText('Lookups go to Quad9 and Cloudflare over encrypted DNS-over-HTTPS.'),
    ).toBeTruthy();
    expect(screen.getByText('Filtering on')).toBeTruthy();
    expect(screen.getByText('Domains on lists')).toBeTruthy();
    expect(screen.getByText('185,636')).toBeTruthy(); // 182,431 + 3,208 − 3 allowlisted
    const providers = screen.getByRole('list', { name: 'DNS-over-HTTPS providers' });
    expect(within(providers).getByText('Quad9')).toBeTruthy();
    expect(within(providers).getByText('Secondary')).toBeTruthy();
    const lists = screen.getByRole('list', { name: 'Blocklists' });
    expect(within(lists).getByText('OISD basic')).toBeTruthy();
    expect(within(lists).getByText(/182,431 domains/)).toBeTruthy();
    const blocked = await screen.findByRole('region', { name: 'Most blocked' });
    expect(within(blocked).getByText('ads.tracker-cdn.net')).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Remove cdn.shop-checkout.net' })).toBeTruthy();
    expect((screen.getByLabelText('Local domain') as HTMLInputElement).value).toBe('home.lan');
  });

  it('stages a list switched off into safe apply', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('switch', { name: 'Use Smart TV trackers' }));
    await waitFor(async () => expect((await staged()).length).toBeGreaterThan(0));
    expect(await staged()).toContainEqual(
      expect.objectContaining({
        config: 'orbo',
        section: 'dnsl_smart_tv_trackers',
        option: 'enabled',
        value: '0',
        label: 'DNS',
      }),
    );
    expect(apply.pending).toBeGreaterThan(0);
  });

  it('adds a list by URL with a name from its host, and checks the URL', async () => {
    render(Page);
    const field = await screen.findByLabelText('Add list by URL');
    await fireEvent.input(field, { target: { value: 'ftp://nope' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Add list' }));
    expect(screen.getByText(/starts with http/)).toBeTruthy();
    await fireEvent.input(field, { target: { value: 'https://lists.example.org/ads.txt' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Add list' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ config: 'orbo', option: 'name', value: 'lists.example.org' }),
      ),
    );
  });

  it('allows a top blocked domain and removes an allowed one', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Allow ads.tracker-cdn.net' }));
    await waitFor(async () => {
      const allow = (await staged()).filter((c) => c.option === 'allow');
      expect(
        allow.some((c) => Array.isArray(c.value) && c.value.some((v) => v === 'ads.tracker-cdn.net')),
      ).toBe(true);
    });
    expect(
      await screen.findByRole('button', { name: 'ads.tracker-cdn.net is on the allowlist' }),
    ).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Remove cdn.shop-checkout.net' }));
    await waitFor(() =>
      expect(screen.queryByRole('button', { name: 'Remove cdn.shop-checkout.net' })).toBeNull(),
    );
  });

  it('turns DNS-over-HTTPS off and the query log off with a privacy note', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('switch', { name: /DNS-over-HTTPS/ }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ config: 'https-dns-proxy', section: 'orbo_doh1' }),
      ),
    );
    await fireEvent.click(await screen.findByRole('button', { name: 'Turn off' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ config: 'dhcp', option: 'logqueries' }),
      ),
    );
  });

  it('stages a new local domain and keeps `local` in step', async () => {
    render(Page);
    const field = (await screen.findByLabelText('Local domain')) as HTMLInputElement;
    await fireEvent.input(field, { target: { value: 'bad domain' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Save' }));
    expect(screen.getByText(/letters, digits, dots and hyphens/)).toBeTruthy();
    await fireEvent.input(field, { target: { value: 'casa.lan' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Save' }));
    await waitFor(async () => {
      const c = await staged();
      expect(c).toContainEqual(
        expect.objectContaining({ option: 'domain', value: 'casa.lan', label: 'Local domain' }),
      );
      expect(c).toContainEqual(expect.objectContaining({ option: 'local', value: '/casa.lan/' }));
    });
  });

  it('statistics (#294): three top lists, 7 days, a device opens its own figures', async () => {
    render(Page);
    const card = await screen.findByRole('region', { name: 'Busiest devices' });
    expect(await screen.findByRole('region', { name: 'Most looked-up' })).toBeTruthy();
    expect(screen.getByText('Answered from cache')).toBeTruthy();
    const first = (await within(card).findAllByRole('button'))[0]!;
    const name = first.querySelector('.name')!.textContent!.trim();
    await fireEvent.click(first);
    const dialog = await screen.findByRole('dialog', { name });
    expect(await within(dialog).findByText('Last lookup')).toBeTruthy();
    expect(within(dialog).getByRole('button', { name: 'Allow ads.tracker-cdn.net' })).toBeTruthy();
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Close' }));
    await fireEvent.click(screen.getByRole('radio', { name: '7 days' }));
    expect(await screen.findByText('Last 7 days')).toBeTruthy();
  });

  it('names an address from a suggestion, and refuses a name already used (#361)', async () => {
    render(Page);
    const names = await screen.findByRole('list', { name: 'Names you gave' });
    expect(within(names).getByText('printer.home.lan')).toBeTruthy();
    expect(within(names).getByText('Other name of nas.home.lan')).toBeTruthy();
    await fireEvent.click(await screen.findByRole('button', { name: 'Name Smart-home hub smart-home-hub' }));
    const form = screen.getByRole('form', { name: 'Add a name' });
    const name = within(form).getByLabelText('Name');
    await fireEvent.input(name, { target: { value: 'nas' } });
    await fireEvent.submit(form);
    expect(within(form).getByText('nas.home.lan is already used by 192.168.1.10.')).toBeTruthy();
    expect(await staged()).toEqual([]);
    await fireEvent.input(name, { target: { value: 'hue' } });
    await fireEvent.submit(form);
    await waitFor(async () => expect((await staged()).length).toBeGreaterThan(0));
    expect(await staged()).toContainEqual(
      expect.objectContaining({
        config: 'dhcp',
        section: 'orbo_name_hue',
        option: 'ip',
        value: '192.168.30.5',
      }),
    );
    expect(await within(names).findByText('hue.home.lan')).toBeTruthy();
  });

  it('edits a name, and keeps one an alias needs (#361)', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Edit printer.home.lan' }));
    const form = screen.getByRole('form', { name: 'Change printer.home.lan' });
    await fireEvent.input(within(form).getByLabelText('IP address'), { target: { value: '192.168.1.21' } });
    await fireEvent.submit(form);
    await waitFor(async () =>
      expect(await staged()).toEqual([
        expect.objectContaining({ section: 'orbo_name_printer', option: 'ip', value: '192.168.1.21' }),
      ]),
    );
    expect(await screen.findByRole('form', { name: 'Add a name' })).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Remove photos.home.lan' }));
    await waitFor(() => expect(screen.queryByText('photos.home.lan')).toBeNull());
  });
});
