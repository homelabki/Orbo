// VPN screen (#52): every `orbo.vpn` write stages into safe apply on the router (the plugin calls
// `orbo.apply stage`); the apply store does the bookkeeping, this says what went wrong in plain words.
import type { ApplyStatus, Result, VpnPeer } from '$api';
import { t } from '$i18n';
import { apply } from '$lib/apply/apply.svelte';
import { describeError } from '$lib/states/describe';
import { fieldError } from './format';

export type Written<T> =
  | { ok: true; data: T }
  | {
      ok: false;
      message: string;
      fields: Record<string, string>;
      /** The router's field codes ("bad-value", …), untranslated (#53: import errors). */
      codes: Record<string, string>;
    };

/** Run a write; on failure, `fields` holds the translated field errors and `message` a sentence. */
export async function write<T>(
  call: () => Promise<Result<T>>,
  statusOf?: (d: T) => ApplyStatus,
): Promise<Written<T>> {
  const r = await apply.stageVia(call, statusOf);
  if (r.ok) return r;
  const fields: Record<string, string> = {};
  const codes = { ...(r.error.fields ?? {}) };
  for (const [k, v] of Object.entries(r.error.fields ?? {})) fields[k] = fieldError(k, v)!;
  if (r.error.kind === 'conflict') return { ok: false, message: t('apply.conflict.stage'), fields, codes };
  const first = Object.values(fields)[0];
  if (r.error.kind === 'invalid' && first) return { ok: false, message: first, fields, codes };
  const d = describeError(r.error);
  return { ok: false, message: `${d.reason} ${d.fix}`, fields, codes };
}

/** A device config the router just made (`addPeer` / `renewPeer`); kept in page memory only. */
export interface Issued {
  peer: VpnPeer;
  config: string;
  /** A new key for an existing device ("QR code"), not a new device. */
  renewed: boolean;
}
