// Stage a change set from the Internet screen into safe apply and say what went wrong in plain words.
import type { ChangeOp } from '$api';
import { t } from '$i18n';
import { apply } from '$lib/apply/apply.svelte';
import { describeError } from '$lib/states/describe';

/** Null when staged (or nothing changed), else the message to show in the dialog or card. */
export async function stage(ops: ChangeOp[], label: string): Promise<string | null> {
  if (!ops.length) return null;
  const r = await apply.stage(ops, label);
  if (r.ok) return null;
  if (r.error.kind === 'conflict') return t('apply.conflict.stage');
  const d = describeError(r.error);
  return `${d.reason} ${d.fix}`;
}

/** Field error text from an ops.ts code ("required", "bad-value", …). */
export const fieldError = (code: string | undefined) => (code ? t(`internet.error.${code}`) : undefined);
