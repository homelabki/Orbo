// install space (#251): what the "Space for apps" card shows, from `orbo.storage space` and the drive
// list. Pure, unit-tested in space.test.ts.
import type { FlashNote, FlashPart, StorageDrive, StorageSpace } from '$api';

/** A drive must be at least this big (router/lib/orbo/space.uc MIN_DRIVE). */
export const MIN_DRIVE = 64 * 1024 * 1024;

/** Drives that may become the install space: big enough, not the overlay itself. */
export function eligibleDrives(drives: StorageDrive[], space: StorageSpace | undefined): StorageDrive[] {
  const ov = space?.overlay;
  if (!ov) return [];
  return drives.filter(
    (d) => d.device !== ov.device && (d.size ?? 0) >= MIN_DRIVE && (d.size ?? 0) > ov.size,
  );
}

/** Percentage of the overlay in use. */
export function overlayPct(space: StorageSpace | undefined): number {
  const o = space?.overlay;
  if (!o || !o.size) return 0;
  return Math.min(100, Math.round(((o.size - o.free) * 100) / o.size));
}

/** Notes worth a sentence (`storage.space.note.<code>`), in a stable order; the verdict says the rest. */
const NOTE_ORDER: FlashNote[] = [
  'no-overlay',
  'extroot',
  'no-mtd',
  'nor',
  'not-ubi',
  'ubi-full',
  'ubi-small',
  'no-ubifs-extroot',
  'backup-firmware',
  'unknown-volume',
  'other-ubi',
];

export function flashNotes(space: StorageSpace | undefined): FlashNote[] {
  const n = space?.flash.notes ?? [];
  return NOTE_ORDER.filter((x) => n.includes(x));
}

/** i18n key for a partition: `storage.space.role.<role>`. */
export const roleKey = (p: FlashPart) => `storage.space.role.${p.role}`;

/** Partition status: `attached` (UBI in use), `used`, `image` (unattached UBI image), `unused`. */
export function partStatus(p: FlashPart): 'attached' | 'used' | 'image' | 'unused' {
  if (p.ubi) return 'attached';
  if (p.in_use) return 'used';
  if (p.ubi_image) return 'image';
  return 'unused';
}

/** Orbo's own `orbo_extra` volume, not in use (it can be removed). */
export function unusedOrboVolume(space: StorageSpace | undefined): { ubi: string; size: number } | null {
  for (const u of space?.flash.ubi ?? [])
    for (const v of u.volumes) if (v.role === 'orbo' && !v.in_use) return { ubi: u.device, size: v.size };
  return null;
}

/** How many times bigger the new space is than the current overlay, rounded down (at least 1). */
export function times(size: number, space: StorageSpace | undefined): number {
  const o = space?.overlay?.size;
  return o ? Math.max(1, Math.floor(size / o)) : 1;
}

/** A job is running. */
export const jobRunning = (space: StorageSpace | undefined) => space?.job?.state === 'running';

/** A failed job worth showing: Orbo's extroot is still off. */
export const jobFailed = (space: StorageSpace | undefined) =>
  space?.job?.state === 'failed' && space.extroot.state === 'off';
