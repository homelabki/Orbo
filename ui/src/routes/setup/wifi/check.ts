// Checks of the Wi-Fi step (#32). Client side: the same rules as `orbo.wizard validate` (SSID 1–32 bytes
// of UTF-8, key 8–63 characters or 64 hex digits, at least one band). Server side: `wizard.validate` on
// the router's defaults with this step's section, issues keyed by network (`lan.key`, `guest.ssid`).
import { backend, type WizardIssue, type WizardPlan, type WizardWifi, type WizardWifiNetwork } from '$api';
import { t } from '$i18n';

export type NetworkId = WizardWifiNetwork['network'];

/** One problem with a field: an i18n code (`setup.wifi.error.*`) and its values. */
export interface FieldIssue {
  code: string;
  params?: Record<string, string | number>;
}
/** Problems by `<network>.<field>` (`lan.ssid`, `guest.key`, `lan.band_ssids.5g`) or `country`. */
export type WifiErrors = Record<string, FieldIssue>;

export const ssidBytes = (s: string): number => new TextEncoder().encode(s).length;

export function ssidError(s: string | undefined): FieldIssue | undefined {
  const n = ssidBytes(s ?? '');
  if (n < 1) return { code: 'required' };
  if (n > 32) return { code: 'too-long', params: { bytes: n } };
  return undefined;
}

export function keyError(n: Pick<WizardWifiNetwork, 'encryption' | 'key'>): FieldIssue | undefined {
  if (n.encryption === 'none') return undefined;
  const key = n.key ?? '';
  if (!key) return { code: 'required' };
  if (/^[0-9A-Fa-f]{64}$/.test(key)) return undefined;
  if (key.length < 8) return { code: 'too-short', params: { count: key.length } };
  if (key.length > 63) return { code: 'too-long', params: { count: key.length } };
  return undefined;
}

/** Client-side problems of the networks that will be sent. */
export function wifiErrors(w: WizardWifi): WifiErrors {
  const out: WifiErrors = {};
  if (!/^[A-Z]{2}$/.test(w.country)) out.country = { code: 'bad-value' };
  for (const n of w.networks) {
    if (!n.enabled) continue;
    const id = n.network;
    const se = ssidError(n.ssid);
    if (se) out[`${id}.ssid`] = se;
    const ke = keyError(n);
    if (ke) out[`${id}.key`] = ke;
    if (!n.bands.length) out[`${id}.bands`] = { code: 'required' };
    for (const [b, s] of Object.entries(n.band_ssids ?? {})) {
      const be = ssidError(s);
      if (be) out[`${id}.band_ssids.${b}`] = be;
    }
  }
  return out;
}

/** This step's router issues keyed like `wifiErrors`, or null when the router could not be asked. */
export async function wifiIssues(base: WizardPlan | null, wifi: WizardWifi): Promise<WifiErrors | null> {
  if (!base) return null;
  const r = await backend.wizard.validate({ ...base, wifi });
  if (!r.ok) return null;
  const out: WifiErrors = {};
  for (const i of r.data.errors.filter((e) => e.step === 'wifi')) {
    const key = issueKey(i, wifi);
    out[key] ??= { code: i.code, ...(i.params ? { params: i.params } : {}) };
  }
  return out;
}

/** `wifi.networks.1.key` → `guest.key`; `wifi.networks.0.bands.2` → `lan.bands`. */
function issueKey(i: WizardIssue, wifi: WizardWifi): string {
  const m = /^wifi\.networks\.(\d+)(?:\.(.+))?$/.exec(i.field);
  if (!m) return i.field.replace(/^wifi\./, '');
  const id = wifi.networks[+m[1]!]?.network ?? 'lan';
  const rest = (m[2] ?? 'ssid').replace(/^bands\.\d+$/, 'bands');
  return `${id}.${rest}`;
}

/**
 * Message for a problem: `setup.wifi.error.<field>.<code>` (field without the network and band, e.g.
 * `key`, `ssid`, `band_ssids`), else `setup.wifi.error.<code>`, else a generic one.
 */
export function issueMessage(key: string, issue: FieldIssue): string {
  const field = key
    .replace(/^(lan|guest|iot)\./, '')
    .replace(/\.(2g|5g|6g)$/, '')
    .replace(/\.\d+$/, '');
  for (const k of [`setup.wifi.error.${field}.${issue.code}`, `setup.wifi.error.${issue.code}`]) {
    const msg = t(k, issue.params);
    if (msg !== k) return msg;
  }
  return t('setup.wifi.error.invalid');
}
