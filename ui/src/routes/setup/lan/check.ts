// Checks of the LAN step (#31). Client side: the same rules as `orbo.wizard validate`, plus overlaps with
// the uplinks' subnets. Server side: `wizard.validate` on the router's defaults with this step's section.
import { backend, type WizardIssue, type WizardLan, type WizardPlan, type WizardSubnet } from '$api';
import { t } from '$i18n';
import { hostRange, inSubnet, intToIp, ipToInt, isIpv4, overlaps } from './ip';

/** One problem with a field: an i18n code (`setup.lan.error.*`) and its values. */
export interface FieldIssue {
  code: string;
  params?: Record<string, string | number>;
}
/** Problems by plan path, e.g. `lan.dhcp.end`. */
export type LanErrors = Record<string, FieldIssue>;

/** An uplink's current subnet (W4 "Fiber ONT answered on DHCP: 84.12.53.201/24"). */
export interface WanSubnet {
  name: string;
  subnet: WizardSubnet;
}

export const DOMAIN = /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/;
export const MIN_MASK = 16;
export const MAX_MASK = 30;
const okMask = (m: unknown): m is number =>
  Number.isInteger(m) && (m as number) >= MIN_MASK && (m as number) <= MAX_MASK;
const okSubnet = (s: WizardSubnet | undefined): s is WizardSubnet =>
  !!s && isIpv4(s.address) && okMask(s.mask);

/** Client-side problems of a LAN section, by field. Empty when the router should accept it. */
export function lanErrors(v: WizardLan, wans: WanSubnet[] = []): LanErrors {
  const out: LanErrors = {};
  const e = (field: string, code: string, params?: FieldIssue['params']) => {
    out[field] ??= { code, ...(params ? { params } : {}) };
  };

  if (!isIpv4(v.address)) e('lan.address', 'bad-value');
  if (!okMask(v.mask)) e('lan.mask', 'out-of-range');
  if (okSubnet(v)) {
    const { min, max } = hostRange(v);
    const range = { min: intToIp(min), max: intToIp(max) };
    if (!inSubnet(v.address, v)) e('lan.address', 'not-host', range);
    for (const k of ['start', 'end'] as const) {
      const ip = v.dhcp[k];
      if (!isIpv4(ip)) e(`lan.dhcp.${k}`, 'bad-value');
      else if (!inSubnet(ip, v)) e(`lan.dhcp.${k}`, 'outside-subnet', range);
    }
    const { start, end } = v.dhcp;
    if (isIpv4(start) && isIpv4(end)) {
      if (ipToInt(start) > ipToInt(end)) e('lan.dhcp.end', 'out-of-range', { min: start });
      const router = ipToInt(v.address);
      if (router >= ipToInt(start) && router <= ipToInt(end))
        e('lan.dhcp.start', 'overlap', { address: v.address });
    }
    for (const w of wans) if (overlaps(v, w.subnet)) e('lan.address', 'overlap-wan', { name: w.name });
  }

  for (const id of ['guest', 'iot'] as const) {
    const s = v[id];
    if (!s) continue;
    if (!isIpv4(s.address)) e(`lan.${id}.address`, 'bad-value');
    else if (!okMask(s.mask)) e(`lan.${id}.mask`, 'out-of-range');
    else if (okSubnet(v) && overlaps(s, v))
      e(`lan.${id}.address`, 'overlap', { other: t('setup.lan.net.lan') });
    else
      for (const w of wans)
        if (overlaps(s, w.subnet)) e(`lan.${id}.address`, 'overlap-wan', { name: w.name });
  }
  if (okSubnet(v.guest) && okSubnet(v.iot) && overlaps(v.guest, v.iot))
    e('lan.iot.address', 'overlap', { other: t('setup.lan.net.guest') });

  const lease = v.dhcp.leasetime;
  if (!Number.isInteger(lease) || lease < 1 || lease > 168) e('lan.dhcp.leasetime', 'out-of-range');
  if (!DOMAIN.test(v.domain ?? '') || v.domain.length > 253) e('lan.domain', 'bad-value');

  if (v.dns.mode === 'custom') {
    const [first, second] = v.dns.servers;
    if (!first) e('lan.dns.servers.0', 'required');
    else if (!isIpv4(first)) e('lan.dns.servers.0', 'bad-value');
    if (second !== undefined && !isIpv4(second)) e('lan.dns.servers.1', 'bad-value');
  }
  return out;
}

/** Number of addresses handed out, or 0 when the range is not valid. */
export function poolSize(v: WizardLan): number {
  const { start, end } = v.dhcp;
  if (!isIpv4(start) || !isIpv4(end)) return 0;
  return Math.max(0, ipToInt(end) - ipToInt(start) + 1);
}

/** This step's errors and warnings from the router, or null when it could not be asked (the review checks again). */
export async function lanIssues(
  base: WizardPlan | null,
  lan: WizardLan,
): Promise<{ errors: WizardIssue[]; warnings: WizardIssue[] } | null> {
  if (!base) return null;
  const r = await backend.wizard.validate({ ...base, lan });
  if (!r.ok) return null;
  return {
    errors: r.data.errors.filter((i) => i.step === 'lan'),
    warnings: r.data.warnings.filter((i) => i.step === 'lan'),
  };
}

/**
 * Message for a problem of `field`: `setup.lan.error.<field>.<code>` (field without `lan.` and list
 * indexes, e.g. `dhcp.start`, `dns.servers`), else `setup.lan.error.<code>`, else a generic one.
 */
export function issueMessage(field: string, issue: FieldIssue): string {
  const sub = field.replace(/^lan\./, '').replace(/\.\d+$/, '');
  for (const key of [`setup.lan.error.${sub}.${issue.code}`, `setup.lan.error.${issue.code}`]) {
    const msg = t(key, issue.params);
    if (msg !== key) return msg;
  }
  return t('setup.lan.error.invalid');
}
