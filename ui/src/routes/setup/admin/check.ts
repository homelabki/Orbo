// Server-side check of the admin step (#23): `wizard.validate` on the router's defaults with this step's
// section, keeping only the issues of this step. The password goes to rpcd only; it is never logged.
import { backend, type WizardAdmin, type WizardIssue, type WizardPlan } from '$api';
import { t } from '$i18n';

/** This step's issues, or null when the router could not be asked (the review step checks again). */
export async function adminIssues(
  base: WizardPlan | null,
  admin: WizardAdmin,
): Promise<WizardIssue[] | null> {
  if (!base) return null;
  const r = await backend.wizard.validate({ ...base, admin });
  if (!r.ok) return null;
  return r.data.errors.filter((e) => e.step === 'admin');
}

/** Message for an issue code (`setup.admin.error.<code>`), or a generic one for a code it does not know. */
export function issueMessage(issue: Pick<WizardIssue, 'code' | 'params'>): string {
  const key = `setup.admin.error.${issue.code}`;
  const msg = t(key, issue.params);
  return msg === key ? t('setup.admin.error.invalid') : msg;
}
