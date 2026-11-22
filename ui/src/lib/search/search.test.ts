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
import { provider as rules } from '../../routes/firewall/search';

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
    const nets = await wifiNetworks!();
    expect(nets.map((n) => n.title)).toEqual(['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT']);
    expect(nets[0]!.subtitle).toMatch(/GHz/);
    const devices = await clients!();
    expect(devices.length).toBeGreaterThanOrEqual(24);
    expect(titles(devices, '192.168.1.42')).toHaveLength(1);
    const fw = await rules!();
    expect(fw.find((r) => r.title === 'Block Old tablet')?.hint).toBe('Blocked');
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
