// Review step (#34): turn the wizard's draft into the one `WizardPlan` the router stages, and the plain-language
// lines of the summary cards. Pure functions (no runes), so they are unit tested on their own.
import type {
  PortInfo,
  PortRole,
  WizardIssue,
  WizardMesh,
  WizardPlan,
  WizardStepId,
  WizardUplink,
  WifiEncryption,
} from '$api';
import { t } from '$i18n';
import type { StepId, WizardMode } from '../steps';

type Sections = Partial<Record<StepId, unknown>>;

const obj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);
const pick = <T>(v: unknown, fallback: T): T => (obj(v) ? (v as T) : fallback);

/**
 * The mesh answers of a mesh node. The frame keeps them in the `internet` section (the step that becomes
 * "Join a mesh" in mesh node mode, #29), either as a `WizardMesh` or under `mesh`. Missing answers stay
 * empty, so `wizard.validate` reports them.
 */
export function meshOf(section: unknown): WizardMesh {
  const s = obj(section) && obj(section.mesh) ? section.mesh : section;
  const str = (v: unknown) => (typeof v === 'string' ? v : '');
  return {
    mode: 'node',
    mesh_id: obj(s) ? str(s.mesh_id) : '',
    ticket: obj(s) ? str(s.ticket) : '',
    backhaul: obj(s) && s.backhaul === 'wired' ? 'wired' : 'wireless',
  };
}

/**
 * The plan to validate and stage: every step's section of the draft, and the router's defaults for the
 * steps not visited. A mesh node sends only `admin`, `system` and `mesh` (its network and Wi-Fi come from
 * the main router).
 */
export function buildPlan(sections: Sections, mode: WizardMode, base: WizardPlan): WizardPlan {
  const admin = pick(sections.admin, base.admin);
  const system = pick(sections.system, base.system);
  if (mode === 'meshNode') return { admin, system, mesh: meshOf(sections.internet) };
  const plan: WizardPlan = { admin, system, mesh: { mode: 'router' } };
  const ports = pick(sections.ports, base.ports);
  const internet = pick(sections.internet, base.internet);
  const lan = pick(sections.lan, base.lan);
  const wifi = pick(sections.wifi, base.wifi);
  if (ports) plan.ports = ports;
  if (internet) plan.internet = internet;
  if (lan) plan.lan = lan;
  if (wifi) plan.wifi = wifi;
  return plan;
}

/** The step to send the user to for an issue: its own step when shown, else Welcome (where the mode is chosen). */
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
  'rejected',
  'expired',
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
      ['iot', ['iot']],
      ['guest', ['guest']],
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
  const proto = t(PROTO[u.proto] ?? 'setup.review.proto.dhcp');
  return priority ? t('setup.review.internet.priority', { proto, n: priority }) : proto;
}

export function encryptionName(e: WifiEncryption): string {
  return t(`setup.review.wifi.enc.${e}`);
}
