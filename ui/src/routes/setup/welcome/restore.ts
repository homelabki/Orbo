// Welcome step (#22): checks on a backup archive before it goes to `orbo.wizard restore`. Pure, no runes.
//
// uhttpd-mod-ubus refuses request bodies over 64 KiB, so through /ubus the base64 archive must stay under
// about 48 KiB (36 KiB of file); the router's own limit (512 KiB) only applies to direct ubus calls
// (docs/api.md › orbo.wizard, issue #66). A `sysupgrade -b` backup is typically 5–30 KiB.

/** Largest base64 archive sent through /ubus. */
export const MAX_BASE64 = 48 * 1024;
/** Largest file that fits once base64 encoded (4 characters per 3 bytes). */
export const MAX_BYTES = Math.floor(MAX_BASE64 / 4) * 3;

/**
 * The Welcome step's section of the draft. `restoring` is set while a restored backup waits for Keep, so the
 * frame leaves the countdown on the Welcome step (it sends other countdowns to the review step) and a reload
 * comes back to it.
 */
export interface WelcomeDraft {
  restoring?: boolean;
}

export const isRestoring = (section: unknown): boolean =>
  !!section && typeof section === 'object' && (section as WelcomeDraft).restoring === true;

export type ArchiveError = 'empty' | 'too-big' | 'not-gzip';

/** Why the file cannot be restored, or null when it looks like a backup (.tar.gz). */
export function checkArchive(bytes: Uint8Array): ArchiveError | null {
  if (bytes.length === 0) return 'empty';
  if (bytes.length > MAX_BYTES) return 'too-big';
  if (bytes.length < 2 || bytes[0] !== 0x1f || bytes[1] !== 0x8b) return 'not-gzip';
  return null;
}

export function toBase64(bytes: Uint8Array): string {
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}
