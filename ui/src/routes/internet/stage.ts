// Stage a change set from the Internet screen into safe apply and say what went wrong in plain words.
import { backend, type ApiError, type ChangeOp, type WizardUplink } from '$api';
import { t } from '$i18n';
import { apply } from '$lib/apply/apply.svelte';
import { describeError } from '$lib/states/describe';
import { repeaterRoles } from './ops';

function message(error: ApiError): string {
  if (error.kind === 'conflict') return t('apply.conflict.stage');
  const d = describeError(error);
  return `${d.reason} ${d.fix}`;
}

/** Null when staged (or nothing changed), else the message to show in the dialog or card. */
export async function stage(ops: ChangeOp[], label: string): Promise<string | null> {
  if (!ops.length) return null;
  const r = await apply.stage(ops, label);
  return r.ok ? null : message(r.error);
}

/** One configured uplink (#425), through the router: its field errors, or a message; both null when staged. */
export async function stageUplink(
  u: WizardUplink,
  label: string,
): Promise<{ fields?: Record<string, string>; failure: string | null }> {
  const r = await apply.stageVia(
    () => backend.wan.setUplink(u, label),
    (st) => st,
  );
  if (r.ok) return { failure: null };
  if (r.error.kind === 'invalid' && r.error.fields) return { fields: r.error.fields, failure: null };
  return { failure: message(r.error) };
}

/**
 * Repeater mode (#182): after the Wi-Fi uplink is staged, the Internet ports become LAN ports through
 * `ports.setRoles`, in the same safe-apply session (its own "Port roles" change set). Null when staged.
 */
export async function stageRepeaterPorts(): Promise<string | null> {
  const r = await backend.ports.getRoles();
  if (!r.ok) return message(r.error);
  const roles = repeaterRoles(r.data.roles);
  if (Object.entries(roles).every(([d, x]) => r.data.roles[d] === x)) return null;
  const s = await backend.ports.setRoles(roles);
  await apply.refresh();
  return s.ok ? null : message(s.error);
}

/** Field error text from an ops.ts code ("required", "bad-value", …). */
export const fieldError = (code: string | undefined) => (code ? t(`internet.error.${code}`) : undefined);
