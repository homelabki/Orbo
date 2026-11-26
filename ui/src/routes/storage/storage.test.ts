// USB & sharing (#77): share names and sections, the change sets staged for SMB and DLNA, and the
// demo's orbo.storage (one drive, eject and mount, minidlna after its install).
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap, type StorageDrive, type UciConfig } from '$api';
import { createMockBackend } from '../../mock/backend';
import { manualClock } from '../../mock/clock';
import { minidlnaConfig } from '../../mock/fixtures';
import {
  addresses,
  bytes,
  dlnaDirOps,
  dlnaOf,
  dlnaToggleOps,
  fsName,
  mediaPath,
  orphanShares,
  sanitizeShareName,
  sectionName,
  shareName,
  shareOf,
  shareOps,
  smbShares,
  unshareOps,
  usedPct,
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
});
