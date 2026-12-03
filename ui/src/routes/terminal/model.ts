// Terminal (#202): where the browser connects to the router's one-shot ttyd, and what an error means.
import type { ApiError, TerminalSession } from '$api';
import { t } from '$i18n';

/**
 * The terminal's URL: the host the page was opened with (the certificate and the browser's trust go
 * with it), on ttyd's port, under the session's secret path. An IPv6 literal falls back to the LAN's
 * IPv4 address, the only one ttyd listens on.
 */
export function terminalUrl(s: TerminalSession, loc: Pick<Location, 'hostname'>): string {
  const host = !loc.hostname || loc.hostname.includes(':') ? s.address : loc.hostname;
  return `${s.tls ? 'https' : 'http'}://${host}:${s.port}${s.path}`;
}

/** A plain-language reason for the errors `orbo.terminal open` documents; null for the generic text. */
export function openError(e: ApiError): string | null {
  const f = e.fields ?? {};
  if (f.interface === 'not-found') return t('terminal.error.lan');
  if (f.tls === 'not-found') return t('terminal.error.tls');
  if (f.port === 'exists') return t('terminal.error.port', { port: 8890 });
  return null;
}
