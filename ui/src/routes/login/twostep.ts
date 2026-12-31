// two-step sign-in (#395): what a refused code means, in words (sign-in screen and Settings).
import type { ApiError } from '$api';
import { t } from '$i18n';
import { describeError } from '$lib/states/describe';

/** The SSH command that turns two-step sign-in off (router/libexec/orbo-twostep). */
export const sshCommand = (username: string) => `/usr/libexec/orbo-twostep off ${username}`;

export function codeError(e: ApiError): string {
  const f = e.fields ?? {};
  if (!f.code) return describeError(e).reason;
  const text = t(`twostep.error.${f.code}`, { seconds: f.wait ?? '' });
  if (f.code !== 'bad-code') return text;
  return [text, f.clock && t('twostep.error.clock'), f.wait && t('twostep.error.wait', { seconds: f.wait })]
    .filter(Boolean)
    .join(' ');
}
