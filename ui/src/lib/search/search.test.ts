import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { backend } from '$api';
import { t } from '$i18n';
import { parseSynonyms, rank, segments, terms } from './rank';
import { loadDynamic, register, resetRegistry, search, staticEntries, type SearchEntry } from './registry';
import { addRecent, clearRecent, readRecent } from './recent';
import { revealField, settingPath, FLASH_CLASS } from './focus';
import { core } from './content';
import { entries as wifiEntries, provider as wifiNetworks } from '../../routes/wifi/search';
import { entries as settingsEntries } from '../../routes/settings/search';
import { provider as clients } from '../../routes/clients/search';
import { provider as rules, entries as firewallEntries } from '../../routes/firewall/search';
import { entries as lanEntries, provider as lanNetworks } from '../../routes/lan/search';
import { entries as internetEntries } from '../../routes/internet/search';
import { entries as dnsEntries } from '../../routes/dns/search';
import { entries as maintenanceEntries } from '../../routes/maintenance/search';
import { apply } from '$lib/apply/apply.svelte';

beforeAll(async () => {
  await backend.session.login('root', 'demo');
});

const synonyms = parseSynonyms(t('search.synonyms'));
const e = (title: string, extra: Partial<SearchEntry> = {}): SearchEntry => ({
  id: title,
  group: 'settings',
  title,
  ...extra,
});
const titles = (entries: SearchEntry[], q: string) =>
  search(entries, q, { synonyms }).flatMap((g) => g.hits.map((h) => h.entry.title));

describe('rank', () => {
  it('scores prefix over word start over inside over fuzzy', () => {
    const prefix = rank(e('Guest Wi-Fi'), 'gue')!.score;
    const word = rank(e('Orbo Guest'), 'gue')!.score;
    const inside = rank(e('Ungues'), 'gue')!.score;
    const fuzzy = rank(e('Gateway update'), 'gue')!.score;
    expect(prefix).toBeGreaterThan(word);
    expect(word).toBeGreaterThan(inside);
    expect(inside).toBeGreaterThan(fuzzy);
    expect(rank(e('Firewall'), 'gue')).toBeNull();
  });

  it('ignores case, accents and hyphens', () => {
    expect(rank(e('Wi-Fi password'), 'wifi')).not.toBeNull();
    expect(rank(e('Orbo-Guest'), 'guest')!.score).toBeGreaterThanOrEqual(70);
    expect(rank(e('Café TV'), 'cafe')).not.toBeNull();
  });

  it('needs every term to match, title or subtitle or keywords', () => {
    expect(rank(e('Wi-Fi password'), 'wifi pass')).not.toBeNull();
    expect(rank(e('Wi-Fi password'), 'wifi zebra')).toBeNull();
    expect(
      rank(e('Living-room TV', { subtitle: '192.168.1.42 · 8C:79:F5:1A:22:41' }), '8c:79'),
    ).not.toBeNull();
    expect(rank(e('Backup', { keywords: ['restore'] }), 'restore')).not.toBeNull();
    // Title beats subtitle.
    expect(rank(e('Reboot'), 'reboot')!.score).toBeGreaterThan(
      rank(e('Maintenance', { keywords: ['reboot'] }), 'reboot')!.score,
    );
  });

  it('expands synonyms at a lower score', () => {
    expect(rank(e('Wi-Fi name'), 'ssid', synonyms)).not.toBeNull();
    expect(rank(e('Wi-Fi name'), 'ssid')).toBeNull();
    expect(rank(e('Reboot router'), 'restart', synonyms)!.score).toBeLessThan(
      rank(e('Reboot router'), 'reboot', synonyms)!.score,
    );
  });

  it('returns highlight ranges in the original title', () => {
    const m = rank(e('Guest Wi-Fi'), 'wifi')!;
    expect(segments('Guest Wi-Fi', m.ranges)).toEqual([
      { text: 'Guest ', mark: false },
      { text: 'Wi-Fi', mark: true },
    ]);
    const f = rank(e('Reboot'), 'rbt')!;
    expect(f.ranges).toEqual([
      [0, 1],
      [2, 3],
      [5, 6],
    ]);
  });

  it('splits queries into normalized terms', () => {
    expect(terms('  Wi-Fi  PASS ')).toEqual(['wifi', 'pass']);
    expect(parseSynonyms('a, b | c | d,e')).toEqual([
      ['a', 'b'],
      ['d', 'e'],
    ]);
  });
});

describe('registry', () => {
  beforeEach(() => resetRegistry());

  it('collects static entries from every source, first id wins', () => {
    const off = register({ entries: () => [e('A'), e('B')] });
    register({ entries: () => [e('B', { subtitle: 'dup' }), e('C')] });
    expect(staticEntries().map((x) => x.title)).toEqual(['A', 'B', 'C']);
    expect(staticEntries()[1]!.subtitle).toBeUndefined();
    off();
    expect(staticEntries().map((x) => x.title)).toEqual(['B', 'C']);
  });

  it('calls providers lazily; a failing provider adds nothing', async () => {
    const good = vi.fn(async () => [e('Laptop', { group: 'clients' })]);
    register({ provider: good });
    register({ provider: () => Promise.reject(new Error('down')) });
    expect(good).not.toHaveBeenCalled();
    const got: SearchEntry[] = [];
    await loadDynamic((more) => got.push(...more));
    expect(got.map((x) => x.title)).toEqual(['Laptop']);
  });

  it('groups results in a fixed order, best first', () => {
    const entries = [
      e('Guest laptop', { group: 'clients' }),
      e('Guest Wi-Fi'),
      e('Turn guest Wi-Fi off', { group: 'actions' }),
      e('Orbo-Guest', { group: 'networks' }),
      e('Guest → Home: blocked', { group: 'rules' }),
      e('Guest port role'),
    ];
    const groups = search(entries, 'gue');
    expect(groups.map((g) => g.group)).toEqual(['actions', 'settings', 'clients', 'networks', 'rules']);
    expect(groups[1]!.hits.map((h) => h.entry.title)).toEqual(['Guest Wi-Fi', 'Guest port role']);
  });

  it('finds the initial content with synonyms', () => {
    register(core);
    register({ entries: wifiEntries });
    register({ entries: settingsEntries });
    const all = staticEntries();
    expect(titles(all, 'password')).toEqual(expect.arrayContaining(['Wi-Fi password', 'Admin password']));
    expect(titles(all, 'ssid')[0]).toBe('Wi-Fi name');
    expect(titles(all, 'restart')[0]).toBe('Reboot router');
    expect(titles(all, 'vlan')).toContain('LAN & VLANs');
    // Every nav item is findable by its label.
    expect(titles(all, 'parental')).toContain('Parental controls');
    // The reboot action asks first.
    const reboot = all.find((x) => x.id === 'action.reboot')!;
    expect(reboot.action?.confirm?.label).toBe('Reboot now');
  });

  it('providers read clients, Wi-Fi networks and firewall rules from the mock router', async () => {
    const nets = (await wifiNetworks!()).filter((n) => n.group === 'networks');
    expect(nets.map((n) => n.title)).toEqual(['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT']);
    expect(nets[0]!.subtitle).toMatch(/GHz/);
    const devices = await clients!();
    expect(devices.length).toBeGreaterThanOrEqual(24);
    expect(titles(devices, '192.168.1.42')).toHaveLength(1);
    const fw = await rules!();
    expect(fw.find((r) => r.title === 'Block Old tablet')?.hint).toBe('Blocked');
  });
});

describe('screen content (#47)', () => {
  const all = () =>
    [
      core,
      ...[
        wifiEntries,
        settingsEntries,
        lanEntries,
        internetEntries,
        firewallEntries,
        dnsEntries,
        maintenanceEntries,
      ].map((x) => ({ entries: x })),
    ].flatMap((m) => m.entries!());

  it('reaches the LAN, Wi-Fi, Internet and Firewall settings with everyday words', () => {
    const a = all();
    expect(titles(a, 'static lease')).toContain('Fixed addresses');
    expect(titles(a, 'dhcp reservation')).toContain('Fixed addresses');
    expect(titles(a, '802.1q')).toContain('VLANs');
    expect(titles(a, 'duckdns')).toContain('Dynamic DNS');
    expect(titles(a, 'pppoe')).toContain('Internet connection');
    expect(titles(a, 'add port forward')[0]).toBe('Add a port forward');
    expect(titles(a, 'channel')).toEqual(expect.arrayContaining(['Wi-Fi channel', 'Channel advisor']));
    expect(titles(a, 'gateway')).toContain('Router address (LAN IP)');
    // "guest" finds the Guest Wi-Fi and the Guest port role.
    expect(titles(a, 'guest')).toEqual(expect.arrayContaining(['Guest Wi-Fi', 'Port roles']));
    // Every setting opens a screen.
    for (const x of a.filter((y) => y.group === 'settings')) expect(x.route).toMatch(/^\//);
  });

  it('providers add the local networks, firewall zones and the guest Wi-Fi actions', async () => {
    const nets = await lanNetworks!();
    expect(nets.map((n) => n.title)).toEqual(['Home network', 'Smart home network', 'Guests network']);
    expect(nets[2]!).toMatchObject({ route: '/lan?network=guest', field: 'network-guest' });
    expect(titles(nets, 'visitor')).toEqual(['Guests network']);
    const fw = await rules!();
    expect(fw.find((r) => r.id.startsWith('zone.') && r.title === 'Guests zone')?.field).toBe('zone-guest');
    const wifi = await wifiNetworks!();
    const off = wifi.find((x) => x.id === 'action.wifi.guestToggle')!;
    expect(off.title).toBe('Turn guest Wi-Fi off');
    expect(off.action?.confirm?.label).toBe('Turn off');
    expect(wifi.find((x) => x.id === 'action.wifi.guestQr')?.route).toBe('/wifi?share=guest');
    await off.action!.run();
    await apply.refresh();
    expect(apply.pending).toBeGreaterThan(0);
    await apply.discard();
  });

  it('answers within 50 ms for 250 clients', () => {
    const clientsList: SearchEntry[] = Array.from({ length: 250 }, (_, i) => ({
      id: `client.${i}`,
      group: 'clients',
      title: `Device ${i} ${['phone', 'laptop', 'tv', 'camera'][i % 4]}`,
      subtitle: `192.168.1.${i % 250} · 00:11:22:33:${(i >> 8).toString(16).padStart(2, '0')}:${(i & 255).toString(16).padStart(2, '0')}`,
    }));
    const entries = [...all(), ...clientsList];
    search(entries, 'warm', { synonyms });
    for (const q of ['gue', 'laptop', '192.168.1.4', '00:11:22', 'wifi pass', 'xqz']) {
      // Best of 10, so a busy test machine (parallel workers, GC, the shared runner) does not decide the result.
      let best = Infinity;
      for (let i = 0; i < 10; i++) {
        const start = performance.now();
        search(entries, q, { synonyms });
        best = Math.min(best, performance.now() - start);
      }
      expect(best).toBeLessThan(50);
    }
  });
});

describe('recent searches', () => {
  beforeEach(() => clearRecent());

  it('keeps the last five, newest first, without duplicates', () => {
    for (const q of ['a', 'b', 'c', 'd', 'e', 'f', 'B']) addRecent(q);
    expect(readRecent()).toEqual(['B', 'f', 'e', 'd', 'c']);
  });

  it('survives broken or unavailable storage', () => {
    localStorage.setItem('orbo.search.recent', '{not json');
    expect(readRecent()).toEqual([]);
    const spy = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('quota');
    });
    expect(addRecent('x')).toEqual(['x']);
    spy.mockRestore();
  });
});

describe('jump to setting', () => {
  afterEach(() => {
    document.body.innerHTML = '';
    vi.useRealTimers();
  });

  it('builds the focus path', () => {
    expect(settingPath('/wifi', 'wifi-password')).toBe('/wifi?focus=wifi-password');
    expect(settingPath('/wifi?tab=a', 'x y')).toBe('/wifi?tab=a&focus=x%20y');
    expect(settingPath('/wifi')).toBe('/wifi');
  });

  it('waits for the field, focuses its control and highlights it for two seconds', async () => {
    vi.useFakeTimers();
    const done = revealField('wifi-password');
    const box = document.createElement('div');
    box.id = 'wifi-password';
    box.innerHTML = '<label>Password <input /></label>';
    vi.advanceTimersByTime(100);
    document.body.append(box);
    await vi.advanceTimersByTimeAsync(100);
    await expect(done).resolves.toBe(true);
    expect(document.activeElement).toBe(box.querySelector('input'));
    expect(box.classList.contains(FLASH_CLASS)).toBe(true);
    vi.advanceTimersByTime(2000);
    expect(box.classList.contains(FLASH_CLASS)).toBe(false);
  });

  it('gives up when the field never appears', async () => {
    vi.useFakeTimers();
    const done = revealField('nope', { timeout: 200 });
    await vi.advanceTimersByTimeAsync(300);
    await expect(done).resolves.toBe(false);
  });
});
