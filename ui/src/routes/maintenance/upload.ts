// Maintenance (#65): send a file to the router in chunks (`orbo.system uploadStart/uploadChunk`). Each
// chunk is at most `chunkMax` base64 characters, so a request stays under uhttpd-mod-ubus's 64 KiB.
import type { ApiError, Backend, Result, SystemUpload } from '$api';

/** Raw bytes per chunk for a base64 limit (whole 3-byte groups). */
export const rawChunk = (chunkMax: number) => Math.floor(chunkMax / 4) * 3;

export function toBase64(bytes: Uint8Array): string {
  let s = '';
  for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(s);
}

export function fromBase64(b64: string): Uint8Array {
  const s = atob(b64);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}

export interface UploadOptions {
  chunkMax: number;
  onProgress?: (sent: number, total: number) => void;
  /** Return true to stop (the upload is cancelled on the router). */
  cancelled?: () => boolean;
}

/** Uploads `data`; resolves to the final `SystemUpload` (state `complete`) or the first error. */
export async function upload(
  api: Pick<Backend, 'maintenance'>,
  kind: 'backup' | 'firmware',
  data: Uint8Array,
  o: UploadOptions,
): Promise<Result<SystemUpload>> {
  let r = await api.maintenance.uploadStart(kind, data.length);
  if (!r.ok) return r;
  const step = rawChunk(o.chunkMax);
  for (let off = 0; off < data.length; off += step) {
    if (o.cancelled?.()) {
      await api.maintenance.uploadCancel();
      return { ok: false, error: { kind: 'unknown', message: 'cancelled' } as ApiError };
    }
    r = await api.maintenance.uploadChunk(off, toBase64(data.subarray(off, off + step)));
    if (!r.ok) return r;
    o.onProgress?.(Math.min(data.length, off + step), data.length);
  }
  return r;
}

/** Saves bytes as a file in the browser. */
export function saveFile(name: string, bytes: Uint8Array, type = 'application/gzip'): void {
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type }));
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
