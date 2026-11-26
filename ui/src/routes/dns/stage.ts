// Stage a change from the DNS screen into safe apply and say what went wrong in plain words.
//
// `orbo.dns set*` stage on the router (label "DNS") and answer the apply status; the shell's apply store
// is then read again so the pending banner shows. The local domain is plain UCI ops through `apply.stage`.
import type { ApplyStatus, ChangeOp, Result } from '$api';
import { t } from '$i18n';
import { apply } from '$lib/apply/apply.svelte';
import { describeError } from '$lib/states/describe';

export interface Failure {
  message: string;
  /** orbo.dns field codes (`servers.0: "bad-value"`), for the form that sent them. */
  fields: Record<string, string>;
}

function failure(r: Result<unknown> & { ok: false }): Failure {
  const fields = r.error.fields ?? {};
  if (r.error.kind === 'conflict') return { message: t('apply.conflict.stage'), fields };
  const d = describeError(r.error);
  return { message: `${d.reason} ${d.fix}`, fields };
}

/** Null when staged (or nothing changed), else what went wrong. */
export async function stageDns(call: () => Promise<Result<ApplyStatus>>): Promise<Failure | null> {
  const r = await call();
  await apply.refresh();
  return r.ok ? null : failure(r);
}

export async function stageOps(ops: ChangeOp[], label: string): Promise<Failure | null> {
  if (!ops.length) return null;
  const r = await apply.stage(ops, label);
  return r.ok ? null : failure(r);
}
