// Server-side check of the system step (#33): `wizard.validate` on the router's defaults with this step's
// section, keeping only the issues of this step.
import { backend, type WizardIssue, type WizardPlan, type WizardSystem } from '$api';
import { t } from '$i18n';

/** This step's issues, or null when the router could not be asked (the review step checks again). */
export async function systemIssues(
  base: WizardPlan | null,
  system: WizardSystem,
): Promise<WizardIssue[] | null> {
  if (!base) return null;
  const r = await backend.wizard.validate({ ...base, system });
  if (!r.ok) return null;
  return r.data.errors.filter((e) => e.step === 'system');
}

/** Message for an issue (`setup.system.error.<field>.<code>`, then `setup.system.error.<code>`). */
export function issueMessage(issue: Pick<WizardIssue, 'field' | 'code' | 'params'>): string {
  const field = issue.field.split('.').pop();
  for (const key of [`setup.system.error.${field}.${issue.code}`, `setup.system.error.${issue.code}`]) {
    const msg = t(key, issue.params);
    if (msg !== key) return msg;
  }
  return t('setup.system.error.invalid');
}

/** RFC 1123 label, like the router checks it. */
export const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
