// Parental controls (#57): every change goes through an `orbo.parental` method that stages into safe
// apply (pending banner, apply with rollback, Keep / Revert). This turns its answer into plain words.
import type { ApplyStatus, Result } from '$api';
import { t } from '$i18n';
import { apply } from '$lib/apply/apply.svelte';
import { describeError } from '$lib/states/describe';

export interface Failure {
  message: string;
  /** `group.name`, `schedule.start`, … → message. */
  fields: Record<string, string>;
}

/** Field error text from a plugin code ("required", "bad-value", …). */
export const fieldError = (code: string | undefined) => (code ? t(`parental.error.${code}`) : undefined);

/** Null when staged (or nothing changed), else what to show. */
export async function stage(call: () => Promise<Result<ApplyStatus>>): Promise<Failure | null> {
  const r = await apply.stageVia(call);
  if (r.ok) return null;
  if (r.error.kind === 'conflict') return { message: t('apply.conflict.stage'), fields: {} };
  const fields: Record<string, string> = {};
  for (const [k, v] of Object.entries(r.error.fields ?? {})) fields[k] = fieldError(v)!;
  if (r.error.kind === 'invalid' && Object.keys(fields).length)
    return { message: t('parental.error.fields'), fields };
  const d = describeError(r.error);
  return { message: `${d.reason} ${d.fix}`, fields };
}
