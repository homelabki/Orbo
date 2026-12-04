// storage (#77): the demo's `orbo.storage`, following router/ucode/orbo-storage.uc. One USB drive,
// "Photos" (exFAT, 64 GB, 41 GB free) at /mnt/sda1, automount on. Shares are plain UCI (`ksmbd`,
// `minidlna`) in the backend's configs, staged through safe apply like any change.
import { err, ok, type Result } from '../api/errors';
import type { StorageDrive, StorageFolders, StorageStatus, UciConfig } from '../api/types';

/** What survives a reload: the drive was ejected, automount is off. */
export interface MockStorage {
  ejected?: boolean;
  automountOff?: boolean;
}

export const DEMO_DRIVE: StorageDrive = {
  device: '/dev/sda1',
  label: 'Photos',
  fs: 'exfat',
  uuid: '6A3F-1C22',
  mount: '/mnt/sda1',
  size: 64_013_910_016,
  free: 41_221_472_256,
  usb: true,
};

export interface StorageCtx {
  installed: Record<string, boolean>;
  /** The running `minidlna` config, if any. */
  minidlna?: UciConfig;
  /** install space (#251): the drive was made the install space (formatted); `active` after the restart. */
  extroot?: { device: string; active: boolean };
}

export function status(st: MockStorage, c: StorageCtx): StorageStatus {
  // Without kmod-usb-storage the drive is not seen at all.
  const ex = c.extroot?.device === DEMO_DRIVE.device ? c.extroot : undefined;
  const drives: StorageDrive[] = !c.installed.storage
    ? []
    : ex?.active
      ? [] // install space (#251): the overlay now, a system disk
      : ex
        ? [
            {
              device: DEMO_DRIVE.device,
              label: 'orbo-extroot',
              fs: 'ext4',
              uuid: 'e7f1c2a4-0b5d-4c3e-9a61-2f8d7b3c1e90',
              mount: null,
              size: 64_021_856_256,
              usb: true,
            },
          ]
        : [
            st.ejected
              ? {
                  device: DEMO_DRIVE.device,
                  label: 'Photos',
                  fs: 'exfat',
                  uuid: DEMO_DRIVE.uuid,
                  mount: null,
                  size: 64_021_856_256,
                  usb: true,
                }
              : { ...DEMO_DRIVE },
          ];
  const dlnaOn = Object.values(c.minidlna ?? {}).some((s) => s['.type'] === 'minidlna' && s.enabled === '1');
  return {
    drives,
    automount: !!c.installed.storage && !st.automountOff,
    smb: { installed: !!c.installed.smb, running: !!c.installed.smb },
    dlna: { installed: !!c.installed.dlna, running: !!c.installed.dlna && dlnaOn },
  };
}

export function mount(st: MockStorage, c: StorageCtx, call: string): Result<StorageStatus> {
  if (!c.installed.storage)
    return err('not-found', 'block-mount is not installed', {
      call,
      code: 4,
      fields: { package: 'not-found' },
    });
  delete st.automountOff;
  delete st.ejected;
  return ok(status(st, c));
}

export function eject(st: MockStorage, c: StorageCtx, device: string, call: string): Result<StorageStatus> {
  if (!device)
    return err('invalid', 'device must be a drive from status', { call, fields: { device: 'required' } });
  if (!/^\/dev\/[A-Za-z0-9]{1,32}$/.test(device))
    return err('invalid', 'device must be a drive from status', { call, fields: { device: 'bad-value' } });
  if (!status(st, c).drives.some((d) => d.device === device))
    return err('not-found', `${device} is not a drive`, { call, code: 4, fields: { device: 'not-found' } });
  st.ejected = true;
  return ok(status(st, c));
}

/** DLNA folders (#171): the demo drive's folders, following orbo.storage.folders. */
export const DEMO_FOLDERS: Record<string, string[]> = {
  '/mnt/sda1': ['Camera', 'Holidays 2025', 'Music', 'Videos'],
  '/mnt/sda1/Videos': ['Concerts', 'Family'],
};

export function folders(st: MockStorage, c: StorageCtx, path: string, call: string): Result<StorageFolders> {
  if (!path)
    return err('invalid', 'path must be a drive or share folder', { call, fields: { path: 'required' } });
  const p = path.replace(/\/+$/, '');
  if (!p.startsWith('/') || p.split('/').some((s) => s === '.' || s === '..'))
    return err('invalid', 'path must be a drive or share folder', { call, fields: { path: 'bad-value' } });
  const roots = status(st, c)
    .drives.map((d) => d.mount)
    .filter((m): m is string => !!m);
  if (!roots.some((r) => p === r || p.startsWith(`${r}/`)))
    return err('invalid', 'path must be a drive or share folder', { call, fields: { path: 'not-allowed' } });
  const parent = p.slice(0, p.lastIndexOf('/'));
  const exists = p in DEMO_FOLDERS || !!DEMO_FOLDERS[parent]?.includes(p.slice(parent.length + 1));
  const known = DEMO_FOLDERS[p] ?? [];
  if (!exists)
    return err('not-found', `${p} is not a folder`, { call, code: 4, fields: { path: 'not-found' } });
  return ok({ path: p, folders: [...known] });
}
