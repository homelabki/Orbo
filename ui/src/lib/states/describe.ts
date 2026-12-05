// Turns an ApiError into what the user reads: what failed, why, and how to fix it. Pure, no runes.
import type { ApiError } from '$api';
import { t } from '$i18n';

export interface ErrorText {
  /** "Orbo could not load the Wi-Fi status." */
  title: string;
  /** What happened, in plain words: "The router did not answer in time." */
  reason: string;
  /** What to do about it: "It may be busy. Try again in a few seconds." */
  fix: string;
}

/** `what` names the thing that failed to load, e.g. "the Wi-Fi status". */
export function describeError(error: ApiError, what?: string): ErrorText {
  return {
    title: what ? t('error.title', { what }) : t('error.titleGeneric'),
    reason: t(`error.${error.kind}`),
    // #310: "Check the highlighted values" only when the router named some.
    fix:
      error.kind === 'invalid' && !Object.keys(error.fields ?? {}).length
        ? t('error.invalid.fixNoFields')
        : t(`error.${error.kind}.fix`),
  };
}

/**
 * The browser got no answer from the router at all: transport failure, or our own request timeout.
 * A ubus-level timeout carries a status code; the router answered, so the connection is fine.
 */
export function isConnectionError(error: ApiError): boolean {
  return error.kind === 'network' || (error.kind === 'timeout' && error.code === undefined);
}

/** The "Technical details" lines: call, code, message and when it happened. Labels are translated. */
export function errorDetails(error: ApiError, at?: Date): string {
  const lines = [
    error.call && `${t('error.detailsCall')}: ${error.call}`,
    error.code !== undefined && `${t('error.detailsCode')}: ${error.code}`,
    `${t('error.detailsMessage')}: ${error.message}`,
    ...Object.entries(error.fields ?? {}).map(([k, v]) => `${k}: ${v}`),
    at && `${t('error.detailsTime')}: ${at.toLocaleTimeString([], { hour12: false })}`,
  ];
  return lines.filter(Boolean).join('\n');
}

/** Bytes as "63 KB" / "1.4 MB" (binary units, like apk and `df -h`). */
export function formatSize(bytes: number): string {
  if (bytes < 1024) return t('size.b', { n: bytes });
  if (bytes < 1024 * 1024) return t('size.kb', { n: Math.round(bytes / 1024) });
  const mb = bytes / (1024 * 1024);
  return t('size.mb', { n: mb < 10 ? mb.toFixed(1) : Math.round(mb) });
}
