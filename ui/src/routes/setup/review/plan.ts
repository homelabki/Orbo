// Review step (#34): turn the wizard's draft into the one `WizardPlan` the router stages, and the plain-language
// lines of the summary cards. Pure functions (no runes), so they are unit tested on their own.
import type {
  FeatureId,
  PortInfo,
  PortRole,
  WizardIssue,
  WizardPlan,
  WizardStepId,
  WizardUplink,
  WifiEncryption,
} from '$api';
import { providerOf } from '$lib/uplink/uplink';
import { t } from '$i18n';
import { rolesForMode, tvProvider } from '../ports/roles';
import type { StepId } from '../steps';

type Sections = Partial<Record<StepId, unknown>>;

const obj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);
const pick = <T>(v: unknown, fallback: T): T => (obj(v) ? (v as T) : fallback);

/**
 * The plan to validate and stage: every step's section of the draft, and the router's defaults for the
 * steps not visited.
 */
export function buildPlan(sections: Sections, base: WizardPlan): WizardPlan {
  const admin = pick(sections.admin, base.admin);
  const system = pick(sections.system, base.system);
  const plan: WizardPlan = { admin, system };
  const ports = pick(sections.ports, base.ports);
  const internet = pick(sections.internet, base.internet);
  const lan = pick(sections.lan, base.lan);
  const wifi = pick(sections.wifi, base.wifi);
  // switch mode (#401): a role of the other mode, chosen before the mode changed.
  // TV box port (#425): the provider was changed for one without a TV service.
  if (ports) {
    const tv = tvProvider(internet);
    plan.ports = { ...ports, roles: rolesForMode(ports.roles, internet?.mode === 'switch', !!tv) };
    // The serial number of a Livebox: for no other provider.
    if (tv !== 'orange') delete plan.ports.tv;
  }
  if (internet) plan.internet = internet;
  if (lan) plan.lan = lan;
  if (wifi) plan.wifi = wifi;
  // router packages (#403)
  if (obj(sections.review) && sections.review.router_packages === false) plan.router_packages = false;
  return plan;
}

/**
 * router packages (#403): the optional packages the router installs after this setup, like `router_features` of
 * router/lib/orbo/wizard.uc. An access point, a satellite, bridge mode or a switch needs none.
 */
export function routerFeatures(plan: WizardPlan): FeatureId[] {
  const inet = plan.internet;
  if (!['single', 'dual', 'wwan'].includes(inet?.mode ?? 'single') || inet?.wwan?.bridge) return [];
  const ids: FeatureId[] = Object.values(plan.ports?.roles ?? {}).includes('tv') ? ['igmpproxy'] : []; // #425
  if (plan.router_packages !== false) return [...ids, 'mwan3', 'sqm', 'wireguard', 'doh'];
  if (inet?.mode === 'dual') ids.push('mwan3');
  if (plan.lan?.dns.mode === 'encrypted') ids.push('doh');
  return ids;
}

/** The step to send the user to for an issue: its own step when shown, else Welcome. */
export function stepFor(step: WizardStepId, shown: StepId[]): StepId {
  return shown.includes(step) ? step : 'welcome';
}

const ISSUE_CODES = new Set([
  'required',
  'too-short',
  'too-long',
  'bad-value',
  'bad-key',
  'no-key',
  'not-found',
  'out-of-range',
  'outside-subnet',
  'overlap',
  'too-many',
  'no-wan',
  'no-modem',
  'no-radio',
  'exists',
  'request-port',
  'reconnect',
  // switch mode (#401)
  'no-home',
  'uplink-port',
  'no-trunk',
  'later', // router packages (#403)
  'no-tv', // TV box port (#425)
]);

/** One sentence for a validation issue, e.g. "Too short: at least 10 characters." */
export function issueText(issue: WizardIssue): string {
  const code = ISSUE_CODES.has(issue.code) ? issue.code : 'other';
  return t(`setup.review.issue.${code}`, { code: issue.code, ...(issue.params ?? {}) });
}

/* ── summary lines ─────────────────────────────────────────────────── */

/** "2 for internet, 2 for home devices, 1 for smart home, 1 for guests." */
export function portsLine(roles: Record<string, PortRole>): string {
  const count = (rs: PortRole[]) => Object.values(roles).filter((r) => rs.includes(r)).length;
  const parts = (
    [
      ['internet', ['wan', 'wan2']],
      ['lan', ['lan']],
      ['trunk', ['trunk']],
      ['iot', ['iot']],
      ['guest', ['guest']],
      ['tv', ['tv']],
      ['off', ['off']],
    ] as const
  )
    .map(([k, rs]) => [k, count([...rs])] as const)
    .filter(([, n]) => n > 0)
    .map(([k, n]) => t(`setup.review.ports.${k}`, { n }));
  return parts.length ? t('setup.review.ports.line', { list: parts.join(', ') }) : '';
}

const PROTO: Record<WizardUplink['proto'], string> = {
  dhcp: 'setup.review.proto.dhcp',
  pppoe: 'setup.review.proto.pppoe',
  static: 'setup.review.proto.static',
  modem: 'setup.review.proto.modem',
};

/** "Fiber · Port 1" for an uplink. */
export function uplinkName(u: WizardUplink, ports: PortInfo[], roles: Record<string, PortRole>): string {
  const dev = Object.keys(roles).find((d) => roles[d] === u.interface);
  const port = ports.find((p) => p.device === dev);
  const name =
    u.name || t(u.interface === 'wan' ? 'setup.review.internet.first' : 'setup.review.internet.second');
  return port ? t('setup.review.internet.onPort', { name, port: port.label }) : name;
}

/** "DHCP · priority 1". */
export function uplinkNote(u: WizardUplink, priority?: number): string {
  const proto = t(
    providerOf(u) ? `uplink.kind.${providerOf(u)}` : (PROTO[u.proto] ?? 'setup.review.proto.dhcp'),
  ); // #425
  return priority ? t('setup.review.internet.priority', { proto, n: priority }) : proto;
}

export function encryptionName(e: WifiEncryption): string {
  return t(`setup.review.wifi.enc.${e}`);
}
