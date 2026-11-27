// USB & sharing (#77): the screen's view of `orbo.storage` status and the `ksmbd` / `minidlna` UCI
// configs, and the change sets it stages through safe apply. See docs/api.md › orbo.storage.
//
// - An SMB share is a ksmbd `share` section `orbo_<name>` with the share name from the drive label
//   (`[A-Za-z0-9_-]`, unique), the drive's mount point, guest access and `read_only` yes/no.
// - DLNA is minidlna's `config` section: `enabled`, `media_dir` (the shared drives it indexes) and
//   `friendly_name` (the router's hostname).
import type { ChangeOp, StorageDrive, UciConfig, UciSection } from '$api';

const opt = (s: UciSection | undefined, k: string): string | undefined => {
  const v = s?.[k];
  return typeof v === 'string' ? v : undefined;
};
const list = (s: UciSection | undefined, k: string): string[] => {
  const v = s?.[k];
  return Array.isArray(v) ? v : typeof v === 'string' ? [v] : [];
};
const sections = (cfg: UciConfig | undefined, type: string): UciSection[] =>
  Object.values(cfg ?? {})
    .filter((s) => s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

/** Share names at most this long (Windows allows 80). */
export const MAX_SHARE_NAME = 32;

export interface SmbShare {
  section: string;
  name: string;
  path: string;
  readOnly: boolean;
}

/** The ksmbd shares, in file order. */
export function smbShares(cfg: UciConfig | undefined): SmbShare[] {
  return sections(cfg, 'share')
    .map((s) => ({
      section: s['.name'],
      name: opt(s, 'name') ?? s['.name'],
      path: opt(s, 'path') ?? '',
      readOnly: /^(1|yes|true|on)$/i.test(opt(s, 'read_only') ?? 'no'),
    }))
    .filter((s) => s.path !== '');
}

/** The share of a drive (by mount point), if any. */
export const shareOf = (d: StorageDrive, shares: SmbShare[]) =>
  d.mount ? shares.find((s) => s.path === d.mount) : undefined;

/** Shares whose folder is not on a connected drive (unplugged or ejected). */
export const orphanShares = (drives: StorageDrive[], shares: SmbShare[]) =>
  shares.filter((s) => !drives.some((d) => d.mount === s.path));

/** "Photos", or "sda1" for a drive without a label. */
export const driveName = (d: StorageDrive) => d.label || d.device.replace(/^\/dev\//, '');

/** A label as a share name: `[A-Za-z0-9_-]`, other characters become `-`. */
export function sanitizeShareName(label: string): string {
  return label
    .replace(/[^A-Za-z0-9_-]+/g, '-')
    .replace(/^[-_]+|[-_]+$/g, '')
    .slice(0, MAX_SHARE_NAME)
    .replace(/[-_]+$/, '');
}

/** The share name for a drive, unique among `taken` (case-insensitive, as SMB compares them). */
export function shareName(d: StorageDrive, taken: string[]): string {
  const base =
    sanitizeShareName(d.label ?? '') || sanitizeShareName(d.device.replace(/^\/dev\//, '')) || 'drive';
  const used = new Set(taken.map((n) => n.toLowerCase()));
  let name = base;
  for (let i = 2; used.has(name.toLowerCase()); i++) {
    const suffix = `-${i}`;
    name = base.slice(0, MAX_SHARE_NAME - suffix.length) + suffix;
  }
  return name;
}

/** The UCI section for a share name (`[A-Za-z0-9_]`), unique in the config. */
export function sectionName(name: string, cfg: UciConfig | undefined): string {
  const base = `orbo_${name.replace(/[^A-Za-z0-9_]/g, '_')}`;
  let s = base;
  for (let i = 2; cfg?.[s]; i++) s = `${base}_${i}`;
  return s;
}

/** Share a mounted drive on the network (guest access, read-write unless `readOnly`). */
export function shareOps(d: StorageDrive, cfg: UciConfig | undefined, readOnly = false): ChangeOp[] {
  if (!d.mount) return [];
  const name = shareName(
    d,
    smbShares(cfg).map((s) => s.name),
  );
  return [
    {
      op: 'add',
      config: 'ksmbd',
      type: 'share',
      name: sectionName(name, cfg),
      values: {
        name,
        path: d.mount,
        read_only: readOnly ? 'yes' : 'no',
        guest_ok: 'yes',
        force_root: '1',
        create_mask: '0666',
        dir_mask: '0777',
        browseable: 'yes',
      },
    },
  ];
}

export const readOnlyOps = (s: SmbShare, readOnly: boolean): ChangeOp[] => [
  { op: 'set', config: 'ksmbd', section: s.section, values: { read_only: readOnly ? 'yes' : 'no' } },
];

/** Stop sharing: the share goes, and DLNA stops indexing that folder (and turns off if it was the last). */
export function unshareOps(s: SmbShare, dlnaCfg: UciConfig | undefined): ChangeOp[] {
  const ops: ChangeOp[] = [{ op: 'delete', config: 'ksmbd', section: s.section }];
  const d = dlnaOf(dlnaCfg);
  if (d && d.dirs.includes(s.path)) ops.push(...dlnaDirOps(d, s.path, false));
  return ops;
}

/* ── DLNA (minidlna) ──────────────────────────────────────────────────── */

export interface Dlna {
  section: string;
  enabled: boolean;
  /** Folders indexed (media_dir without its `A,` / `V,` / `P,` type prefix). */
  dirs: string[];
  /** media_dir as written. */
  raw: string[];
  friendlyName?: string;
}

/** `V,/mnt/sda1/Videos` → `/mnt/sda1/Videos`. */
export const mediaPath = (entry: string) => entry.replace(/^[AVPI]+,/i, '');

export function dlnaOf(cfg: UciConfig | undefined): Dlna | null {
  const s = cfg?.config?.['.type'] === 'minidlna' ? cfg.config : sections(cfg, 'minidlna')[0];
  if (!s) return null;
  const raw = list(s, 'media_dir');
  return {
    section: s['.name'],
    enabled: opt(s, 'enabled') === '1',
    dirs: raw.map(mediaPath),
    raw,
    friendlyName: opt(s, 'friendly_name'),
  };
}

/**
 * DLNA on or off. Turning it on names it after the router and, when it indexes none of the shared
 * drives yet (the package default is `/mnt`), points it at all of them.
 */
export function dlnaToggleOps(d: Dlna, on: boolean, shared: string[], hostname: string): ChangeOp[] {
  if (!on) return [{ op: 'set', config: 'minidlna', section: d.section, values: { enabled: '0' } }];
  const values: Record<string, string | string[]> = { enabled: '1' };
  if (hostname) values.friendly_name = hostname;
  if (!d.dirs.some((p) => shared.includes(p)) && shared.length) values.media_dir = [...shared];
  return [{ op: 'set', config: 'minidlna', section: d.section, values }];
}

/** Index a shared drive or not. The last folder off turns DLNA off. */
export function dlnaDirOps(d: Dlna, path: string, on: boolean): ChangeOp[] {
  const raw = on
    ? d.dirs.includes(path)
      ? d.raw
      : [...d.raw, path]
    : d.raw.filter((e) => mediaPath(e) !== path);
  if (!raw.length)
    return [
      { op: 'set', config: 'minidlna', section: d.section, values: { enabled: '0' } },
      { op: 'delete', config: 'minidlna', section: d.section, options: ['media_dir'] },
    ];
  return [{ op: 'set', config: 'minidlna', section: d.section, values: { media_dir: raw } }];
}

/* ── display ─────────────────────────────────────────────────────────── */

/** How Windows and macOS / Linux open a share. */
export function addresses(hostname: string, domain: string, share: string) {
  const host = hostname || 'OpenWrt';
  return {
    windows: `\\\\${host}\\${share}`,
    smb: `smb://${host}${domain ? `.${domain}` : ''}/${share}`,
  };
}

/** The router's hostname (`system.@system[0].hostname`). */
export const hostnameOf = (system: UciConfig | undefined) =>
  opt(sections(system, 'system')[0], 'hostname') ?? 'OpenWrt';

/** The local domain dnsmasq serves (`dhcp.@dnsmasq[0].domain`), `lan` by default. */
export const domainOf = (dhcp: UciConfig | undefined) => opt(sections(dhcp, 'dnsmasq')[0], 'domain') ?? 'lan';

const FS: Record<string, string> = {
  exfat: 'exFAT',
  vfat: 'FAT32',
  fat: 'FAT',
  ntfs: 'NTFS',
  ntfs3: 'NTFS',
  ext2: 'ext2',
  ext3: 'ext3',
  ext4: 'ext4',
  btrfs: 'Btrfs',
  f2fs: 'F2FS',
  hfsplus: 'HFS+',
};
export const fsName = (fs: string | undefined) => (fs ? (FS[fs] ?? fs) : undefined);

/** Bytes as the drive maker counts them (1 GB = 10⁹ bytes): "64.0 GB", "512 MB". */
export function bytes(n: number): string {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0;
  let v = n;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return `${i === 0 ? v : v < 100 ? v.toFixed(1) : Math.round(v)} ${units[i]}`;
}

/** Share of the drive in use, 0-100. */
export const usedPct = (d: StorageDrive) =>
  d.size && d.free !== undefined ? Math.round(((d.size - d.free) / d.size) * 100) : 0;
