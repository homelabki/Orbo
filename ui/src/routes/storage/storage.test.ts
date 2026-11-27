// USB & sharing (#77): share names and sections, the change sets staged for SMB and DLNA, and the
// demo's orbo.storage (one drive, eject and mount, minidlna after its install).
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap, type StorageDrive, type UciConfig } from '$api';
import { createMockBackend } from '../../mock/backend';
import { manualClock } from '../../mock/clock';
import { minidlnaConfig } from '../../mock/fixtures';
import { md4, ntHash } from './nthash';
import {
  accessOps,
  addresses,
  bytes,
  dlnaDirOps,
  dlnaFoldersOf,
  dlnaFoldersOps,
  dlnaOf,
  dlnaToggleOps,
  fsName,
  mediaPath,
  orphanShares,
  removeUserOps,
  sanitizeShareName,
  sectionName,
  shareName,
  shareOf,
  shareOps,
  shareUsersOps,
  smbShares,
  smbUsers,
  unshareOps,
  usedPct,
  userOps,
} from './model';

const drive = (o: Partial<StorageDrive> = {}): StorageDrive => ({
  device: '/dev/sda1',
  label: 'Photos',
  fs: 'exfat',
  mount: '/mnt/sda1',
  size: 64e9,
  free: 41e9,
  usb: true,
  ...o,
});

const share = (name: string, section: string, path: string, ro = 'no') => ({
  '.type': 'share',
  '.name': section,
  '.anonymous': false,
  name,
  path,
  read_only: ro,
});

describe('share names', () => {
  it('keeps letters, digits, - and _, everything else becomes -', () => {
    expect(sanitizeShareName('Photos')).toBe('Photos');
    expect(sanitizeShareName('My Disk (2024)')).toBe('My-Disk-2024');
    expect(sanitizeShareName('  ..Été/Vidéos  ')).toBe('t-Vid-os');
    expect(sanitizeShareName('***')).toBe('');
    expect(sanitizeShareName('x'.repeat(50))).toHaveLength(32);
  });

  it('falls back to the device and stays unique, ignoring case', () => {
    expect(shareName(drive({ label: undefined }), [])).toBe('sda1');
    expect(shareName(drive({ label: '!!!' }), [])).toBe('sda1');
    expect(shareName(drive(), ['photos'])).toBe('Photos-2');
    expect(shareName(drive(), ['Photos', 'Photos-2'])).toBe('Photos-3');
  });

  it('section names are orbo_ + [A-Za-z0-9_], unique in the config', () => {
    expect(sectionName('My-Disk', {})).toBe('orbo_My_Disk');
    const cfg = { orbo_Photos: share('Photos', 'orbo_Photos', '/mnt/x') } as UciConfig;
    expect(sectionName('Photos', cfg)).toBe('orbo_Photos_2');
  });
});

describe('SMB change sets', () => {
  it('shares a mounted drive as a guest share', () => {
    expect(shareOps(drive(), {})).toEqual([
      {
        op: 'add',
        config: 'ksmbd',
        type: 'share',
        name: 'orbo_Photos',
        values: {
          name: 'Photos',
          path: '/mnt/sda1',
          read_only: 'no',
          guest_ok: 'yes',
          force_root: '1',
          create_mask: '0666',
          dir_mask: '0777',
          browseable: 'yes',
        },
      },
    ]);
    expect(shareOps(drive({ mount: null }), {})).toEqual([]);
  });

  it('reads shares, finds orphans, unshares and drops the DLNA folder', () => {
    const cfg = {
      a: share('Photos', 'orbo_Photos', '/mnt/sda1', 'yes'),
      b: share('Old', 'orbo_Old', '/mnt/sdb1'),
    } as unknown as UciConfig;
    const shares = smbShares(cfg);
    expect(shares.map((s) => [s.name, s.readOnly])).toEqual([
      ['Photos', true],
      ['Old', false],
    ]);
    expect(shareOf(drive(), shares)?.section).toBe('orbo_Photos');
    expect(orphanShares([drive()], shares).map((s) => s.name)).toEqual(['Old']);
    const dlna = minidlnaConfig();
    dlna.config!.media_dir = ['/mnt/sda1', 'V,/mnt/sdb1'];
    expect(unshareOps(shares[1]!, dlna)).toEqual([
      { op: 'delete', config: 'ksmbd', section: 'orbo_Old' },
      { op: 'set', config: 'minidlna', section: 'config', values: { media_dir: ['/mnt/sda1'] } },
    ]);
  });

  it('addresses for Windows and macOS', () => {
    expect(addresses('orbo-home', 'lan', 'Photos')).toEqual({
      windows: '\\\\orbo-home\\Photos',
      smb: 'smb://orbo-home.lan/Photos',
    });
  });
});

describe('DLNA change sets', () => {
  it('turning it on names it and replaces the /mnt default with the shared drives', () => {
    const d = dlnaOf(minidlnaConfig())!;
    expect(d).toMatchObject({ section: 'config', enabled: false, dirs: ['/mnt'] });
    expect(dlnaToggleOps(d, true, ['/mnt/sda1'], 'orbo-home')).toEqual([
      {
        op: 'set',
        config: 'minidlna',
        section: 'config',
        values: { enabled: '1', friendly_name: 'orbo-home', media_dir: ['/mnt/sda1'] },
      },
    ]);
    expect(dlnaToggleOps(d, false, [], 'x')).toEqual([
      { op: 'set', config: 'minidlna', section: 'config', values: { enabled: '0' } },
    ]);
  });

  it('adds and removes folders; the last one off turns it off', () => {
    const d = { section: 'config', enabled: true, dirs: ['/mnt/sda1'], raw: ['A,/mnt/sda1'] };
    expect(mediaPath('A,/mnt/sda1')).toBe('/mnt/sda1');
    expect(dlnaDirOps(d, '/mnt/sdb1', true)[0]).toMatchObject({
      values: { media_dir: ['A,/mnt/sda1', '/mnt/sdb1'] },
    });
    expect(dlnaDirOps(d, '/mnt/sda1', false)).toEqual([
      { op: 'set', config: 'minidlna', section: 'config', values: { enabled: '0' } },
      { op: 'delete', config: 'minidlna', section: 'config', options: ['media_dir'] },
    ]);
  });
});

describe('display', () => {
  it('sizes in decimal units, file systems by name', () => {
    expect(bytes(64_013_910_016)).toBe('64.0 GB');
    expect(bytes(41_221_472_256)).toBe('41.2 GB');
    expect(bytes(512e6)).toBe('512 MB');
    expect(bytes(2.5e12)).toBe('2.5 TB');
    expect(fsName('vfat')).toBe('FAT32');
    expect(fsName('ntfs3')).toBe('NTFS');
    expect(fsName('zfs')).toBe('zfs');
    expect(usedPct(drive())).toBe(36);
    expect(usedPct(drive({ free: undefined }))).toBe(0);
  });
});

describe('SMB users (#170)', () => {
  const hex = (b: Uint8Array) => Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
  it('MD4 (RFC 1320 vectors) and the NT hash ksmbd.adduser stores', () => {
    const enc = (s: string) => new TextEncoder().encode(s);
    expect(hex(md4(enc('')))).toBe('31d6cfe0d16ae931b73c59d7e0c089c0');
    expect(hex(md4(enc('abc')))).toBe('a448017aaf21d8525fc10ae87aa6729d');
    expect(hex(md4(enc('1234567890'.repeat(8))))).toBe('e33b4ddc9c38f2199c3e7b164fcc0536');
    expect(ntHash('password')).toBe('iEb36u6PsRetBr3YMLdYbA==');
    expect(ntHash('Été 2025 ✓')).toMatch(/^[A-Za-z0-9+/]{21}[AQgw]==$/);
  });

  const H = 'iEb36u6PsRetBr3YMLdYbA==';
  const cfg = (): UciConfig =>
    ({
      ...{
        orbo_Photos: { ...share('Photos', 'orbo_Photos', '/mnt/sda1'), guest_ok: 'no', users: 'anna bob' },
      },
      user_anna: { '.type': 'orbo_user', '.name': 'user_anna', name: 'anna', password_hash: H },
      user_bob: { '.type': 'orbo_user', '.name': 'user_bob', name: 'bob', password_hash: H },
    }) as unknown as UciConfig;

  it('adds a user or sets a new password for the same name', () => {
    expect(smbUsers(cfg()).map((u) => u.name)).toEqual(['anna', 'bob']);
    expect(userOps('eve.k', H, cfg())).toEqual([
      {
        op: 'add',
        config: 'ksmbd',
        type: 'orbo_user',
        name: 'user_eve_k',
        values: { name: 'eve.k', password_hash: H },
      },
    ]);
    expect(userOps('Anna', H, cfg())).toEqual([
      { op: 'set', config: 'ksmbd', section: 'user_anna', values: { password_hash: H } },
    ]);
  });

  it('reads share access; removing a user drops it from the shares', () => {
    const s = smbShares(cfg())[0]!;
    expect(s).toMatchObject({ guest: false, users: ['anna', 'bob'] });
    expect(smbShares({ a: share('A', 'a', '/x') } as UciConfig)[0]).toMatchObject({ guest: true, users: [] });
    expect(removeUserOps(smbUsers(cfg())[0]!, cfg())).toEqual([
      { op: 'delete', config: 'ksmbd', section: 'user_anna' },
      { op: 'set', config: 'ksmbd', section: 'orbo_Photos', values: { users: 'bob' } },
    ]);
    expect(shareUsersOps(s, [])).toEqual([
      { op: 'delete', config: 'ksmbd', section: 'orbo_Photos', options: ['users'] },
    ]);
    expect(accessOps(s, true)).toEqual([
      { op: 'set', config: 'ksmbd', section: 'orbo_Photos', values: { guest_ok: 'yes' } },
      { op: 'delete', config: 'ksmbd', section: 'orbo_Photos', options: ['users'] },
    ]);
    expect(accessOps({ ...s, users: [] }, false)).toEqual([
      { op: 'set', config: 'ksmbd', section: 'orbo_Photos', values: { guest_ok: 'no' } },
    ]);
  });
});

describe('DLNA folders (#171)', () => {
  const d = dlnaOf({
    config: {
      '.type': 'minidlna',
      '.name': 'config',
      enabled: '1',
      media_dir: ['/mnt/sdb1', 'V,/mnt/sda1/Videos'],
    },
  } as unknown as UciConfig)!;

  it('chosen folders replace the drive, none means the whole drive', () => {
    expect(dlnaFoldersOf(d, '/mnt/sda1')).toEqual(['/mnt/sda1/Videos']);
    expect(dlnaFoldersOps(d, '/mnt/sda1', ['/mnt/sda1/Music', '/mnt/sda1/Camera'])).toEqual([
      {
        op: 'set',
        config: 'minidlna',
        section: 'config',
        values: { media_dir: ['/mnt/sdb1', '/mnt/sda1/Music', '/mnt/sda1/Camera'] },
      },
    ]);
    expect(dlnaFoldersOps(d, '/mnt/sda1', [])[0]).toMatchObject({
      values: { media_dir: ['/mnt/sdb1', '/mnt/sda1'] },
    });
  });

  it('a drive with chosen folders counts as on; off drops its folders, not /mnt/sda10', () => {
    expect(dlnaDirOps(d, '/mnt/sda1', true)[0]).toMatchObject({ values: { media_dir: d.raw } });
    const d2 = { ...d, raw: [...d.raw, '/mnt/sda10'], dirs: [...d.dirs, '/mnt/sda10'] };
    expect(dlnaDirOps(d2, '/mnt/sda1', false)[0]).toMatchObject({
      values: { media_dir: ['/mnt/sdb1', '/mnt/sda10'] },
    });
    expect(dlnaToggleOps({ ...d, enabled: false }, true, ['/mnt/sda1'], 'Orbo')[0]).toMatchObject({
      values: { enabled: '1', friendly_name: 'Orbo' },
    });
  });
});

describe('demo orbo.storage', () => {
  const b = createMockBackend({ clock: manualClock() });
  beforeEach(async () => {
    b.demo.reset();
    unwrap(await b.session.login('root', 'x'));
  });

  it('one Photos drive shared over SMB, DLNA not installed', async () => {
    const s = unwrap(await b.storage.status());
    expect(s.drives).toHaveLength(1);
    expect(s.drives[0]).toMatchObject({ label: 'Photos', fs: 'exfat', mount: '/mnt/sda1', usb: true });
    expect(s).toMatchObject({
      automount: true,
      smb: { installed: true, running: true },
      dlna: { installed: false },
    });
    const ksmbd = unwrap(await b.uci.get('ksmbd'));
    expect(shareOf(s.drives[0]!, smbShares(ksmbd))?.name).toBe('Photos');
    expect((await b.uci.get('minidlna')).ok).toBe(false);
  });

  it('eject, then mount again; errors like the router', async () => {
    let s = unwrap(await b.storage.eject('/dev/sda1'));
    expect(s.drives[0]!.mount).toBeNull();
    expect(s.drives[0]!.free).toBeUndefined();
    s = unwrap(await b.storage.mount());
    expect(s.drives[0]!.mount).toBe('/mnt/sda1');
    const bad = await b.storage.eject('/dev/vda2');
    expect(!bad.ok && bad.error).toMatchObject({ kind: 'not-found', fields: { device: 'not-found' } });
    const worse = await b.storage.eject('sda1; reboot');
    expect(!worse.ok && worse.error).toMatchObject({ kind: 'invalid', fields: { device: 'bad-value' } });
  });

  it('folders of the drive, like the router (#171)', async () => {
    expect(unwrap(await b.storage.folders('/mnt/sda1/'))).toEqual({
      path: '/mnt/sda1',
      folders: ['Camera', 'Holidays 2025', 'Music', 'Videos'],
    });
    expect(unwrap(await b.storage.folders('/mnt/sda1/Music')).folders).toEqual([]);
    const bad = await b.storage.folders('/etc');
    expect(!bad.ok && bad.error.fields).toEqual({ path: 'not-allowed' });
    const gone = await b.storage.folders('/mnt/sda1/Nope');
    expect(!gone.ok && gone.error.fields).toEqual({ path: 'not-found' });
  });
});
