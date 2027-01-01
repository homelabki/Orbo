// Logic of the Internet step (#26): which mode the ports suggest, the uplinks a mode needs, the client-side
// checks (the same rules as `orbo.wizard validate`), router issues mapped to fields, and the UCI preview.
// Dual WAN details (#27, W4b) build on `defaultDual` and `InternetChoice`.
import {
  backend,
  type PortInfo,
  type PortRoles,
  type UplinkProto,
  type WanDetect,
  type WizardDual,
  type WizardInternet,
  type WizardIssue,
  type WizardPlan,
  type WizardUplink,
  type WizardWwan,
} from '$api';
import { satelliteErrors } from '$lib/mesh/mesh'; // mesh (#250)
import { t } from '$i18n';
// #425
import {
  blank,
  dhcpErrors,
  dhcpSettings,
  isProvider,
  PROVIDER_IDS,
  PROVIDERS,
  protoOf,
  providerOf,
  type UplinkKind,
} from '$lib/uplink/uplink';

export type WiredId = 'wan' | 'wan2';
/** The tiles of W4: the three `WizardInternet` modes. */
export type InternetChoice = WizardInternet['mode'];

/** What answered when the router probed an uplink port (`wan.detect`). */
export type Probe = { state: 'checking' } | { state: 'done'; result: WanDetect } | { state: 'failed' };

/** Probes take up to 10 s: their answers are kept, by device, while the page is open. */
export const probeCache = new Map<string, Probe>();

export const WIRED: WiredId[] = ['wan', 'wan2'];
export const PROTOS: UplinkKind[] = ['dhcp', 'pppoe', 'static', 'modem', ...PROVIDER_IDS];

/** One problem with a field: an i18n code (`setup.internet.error.*`) and its values. */
export interface FieldIssue {
  code: string;
  params?: Record<string, string | number>;
}
/** Problems keyed by plan path (`internet.uplinks.0.pppoe.username`, `internet.wwan.key`). */
export type InternetErrors = Record<string, FieldIssue>;

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;
export const isIpv4 = (s: string | undefined): boolean => !!s && IPV4.test(s);
const int = (v: unknown, min: number, max: number) =>
  typeof v === 'number' && Number.isInteger(v) && v >= min && v <= max;

/** The port that has each uplink role. */
export function uplinkPorts(roles: PortRoles, ports: PortInfo[]): Partial<Record<WiredId, PortInfo>> {
  const out: Partial<Record<WiredId, PortInfo>> = {};
  for (const id of WIRED) {
    const dev = Object.keys(roles).find((d) => roles[d] === id);
    const p = dev ? ports.find((x) => x.device === dev) : undefined;
    if (p) out[id] = p;
  }
  return out;
}

/** Two internet ports → two connections; one → single; none → join a Wi-Fi network. */
export function suggestMode(roles: PortRoles): WizardInternet['mode'] {
  const n = WIRED.filter((id) => Object.values(roles).includes(id)).length;
  return n >= 2 ? 'dual' : n === 1 ? 'single' : 'wwan';
}

/** The interfaces a mode uses, in order. */
export const needs = (mode: WizardInternet['mode']): WiredId[] =>
  mode === 'dual' ? ['wan', 'wan2'] : mode === 'single' ? ['wan'] : [];

/** Failover from the first line to the second, checked every 5 s against two public resolvers (W4b). */
export function defaultDual(prev?: WizardDual): WizardDual {
  const keep = (prev?.members ?? []).filter((m) => m.interface === 'wan' || m.interface === 'wan2');
  return {
    policy: prev?.policy ?? 'failover',
    members:
      keep.length === 2
        ? keep
        : [
            { interface: 'wan', metric: 1, weight: 3 },
            { interface: 'wan2', metric: 2, weight: 1 },
          ],
    track_ip: prev?.track_ip?.length ? prev.track_ip : ['1.1.1.1', '9.9.9.9'],
    interval: prev?.interval ?? 5,
    down: prev?.down ?? 3,
  };
}

/** Public resolvers people use as ping targets, by address: their name in `setup.internet.dual.target.*`. */
export const KNOWN_TARGETS: Record<string, string> = {
  '1.1.1.1': 'cloudflare',
  '1.0.0.1': 'cloudflare',
  '9.9.9.9': 'quad9',
  '149.112.112.112': 'quad9',
  '8.8.8.8': 'google',
  '8.8.4.4': 'google',
  '208.67.222.222': 'opendns',
};
export const MAX_TARGETS = 4;

/** The wired lines of `d` in the order the user put them (first = used first). */
export const wiredOrder = (d: WizardDual): WiredId[] => {
  const wired = d.members.filter((m) => m.interface !== 'wwan');
  const order = [...wired].sort((a, b) => a.metric - b.metric).map((m) => m.interface as WiredId);
  return order.length === 2 ? order : ['wan', 'wan2'];
};

/**
 * The `dual` section sent to the router: failover gives the lines metrics 1, 2 in order; load balancing
 * gives both metric 1 and shares by weight. The Wi-Fi backup, when on, comes last with weight 1.
 */
export function dualFor(d: WizardDual, backup: boolean): WizardDual {
  const order = wiredOrder(d);
  const weight = (id: WiredId) => d.members.find((m) => m.interface === id)?.weight ?? 1;
  const members: WizardDual['members'] = order.map((id, i) => ({
    interface: id,
    metric: d.policy === 'balance' ? 1 : i + 1,
    weight: weight(id),
  }));
  if (backup)
    members.push({ interface: 'wwan', metric: Math.max(...members.map((m) => m.metric)) + 1, weight: 1 });
  return { ...d, members, track_ip: [...d.track_ip] };
}

/** Problems with the dual WAN details (W4b), the same rules as `orbo.wizard validate`. */
export function dualErrors(d: WizardDual, wwan?: WizardWwan): InternetErrors {
  const out: InternetErrors = {};
  d.members.forEach((m, i) => {
    if (!int(m.weight, 1, 1000)) out[`internet.dual.members.${i}.weight`] = { code: 'out-of-range' };
  });
  if (!d.track_ip.length) out['internet.dual.track_ip'] = { code: 'required' };
  else if (d.track_ip.length > MAX_TARGETS)
    out['internet.dual.track_ip'] = { code: 'too-many', params: { max: MAX_TARGETS } };
  d.track_ip.forEach((ip, i) => {
    if (!isIpv4(ip)) out[`internet.dual.track_ip.${i}`] = { code: 'bad-value' };
  });
  if (!int(d.interval, 1, 60)) out['internet.dual.interval'] = { code: 'out-of-range' };
  if (!int(d.down, 1, 10)) out['internet.dual.down'] = { code: 'out-of-range' };
  return wwan?.backup ? { ...out, ...wwanErrors(wwan) } : out;
}

/** Switch an uplink's connection type, keeping what was typed for the others. */
export function withProto(u: WizardUplink, kind: UplinkKind, modem?: string): WizardUplink {
  const proto: UplinkProto = protoOf(kind);
  const next: WizardUplink = { ...u, proto };
  for (const p of PROVIDER_IDS) delete next[p];
  if (isProvider(kind)) return { ...next, ...(u[kind] ? { [kind]: u[kind] } : blank(kind)) };
  if (proto === 'pppoe') next.pppoe ??= { username: '', password: '' };
  if (proto === 'static') next.static ??= { address: '', mask: 24, gateway: '', dns: [] };
  if (proto === 'modem') next.modem ??= { device: modem ?? '', apn: '' };
  return next;
}

/** Only the settings of the chosen type go to the router. */
export function cleanUplink(u: WizardUplink): WizardUplink {
  const out: WizardUplink = { interface: u.interface, proto: u.proto };
  if (u.name) out.name = u.name;
  if (u.proto === 'pppoe' && u.pppoe) out.pppoe = { ...u.pppoe };
  if (u.proto === 'static' && u.static) out.static = { ...u.static, dns: u.static.dns.filter(Boolean) };
  if (u.proto === 'modem' && u.modem) out.modem = { ...u.modem };
  return { ...out, ...dhcpSettings(u) };
}

/** `saved`: the Orange login whose password the router has (#425). */
export function uplinkErrors(u: WizardUplink, i: number, saved?: string): InternetErrors {
  const f = `internet.uplinks.${i}`;
  const out: InternetErrors = {};
  if (u.name !== undefined && u.name.length > 32) out[`${f}.name`] = { code: 'too-long' };
  for (const [k, code] of Object.entries(dhcpErrors(u, saved))) out[`${f}.${k}`] = { code };
  if (u.proto === 'pppoe') {
    if (!u.pppoe?.username) out[`${f}.pppoe.username`] = { code: 'required' };
    if (!u.pppoe?.password) out[`${f}.pppoe.password`] = { code: 'required' };
    if (u.pppoe?.vlan !== undefined && !int(u.pppoe.vlan, 1, 4094))
      out[`${f}.pppoe.vlan`] = { code: 'out-of-range' };
  } else if (u.proto === 'static') {
    const s = u.static;
    if (!isIpv4(s?.address)) out[`${f}.static.address`] = { code: s?.address ? 'bad-value' : 'required' };
    if (!int(s?.mask, 1, 32)) out[`${f}.static.mask`] = { code: 'out-of-range' };
    if (!isIpv4(s?.gateway)) out[`${f}.static.gateway`] = { code: s?.gateway ? 'bad-value' : 'required' };
    (s?.dns ?? []).forEach((d, j) => {
      if (d && !isIpv4(d)) out[`${f}.static.dns.${j}`] = { code: 'bad-value' };
    });
  } else if (u.proto === 'modem') {
    if (!u.modem?.device) out[`${f}.proto`] = { code: 'no-modem' };
    if (!u.modem?.apn) out[`${f}.modem.apn`] = { code: 'required' };
  }
  return out;
}

export function wwanErrors(w: WizardWwan | undefined): InternetErrors {
  if (!w?.ssid) return { 'internet.wwan.ssid': { code: w?.hidden ? 'name-required' : 'required' } };
  if (new TextEncoder().encode(w.ssid).length > 32) return { 'internet.wwan.ssid': { code: 'too-long' } };
  if (w.encryption === 'none') return {};
  const k = w.key ?? '';
  if (!k) return { 'internet.wwan.key': { code: 'required' } };
  if (/^[0-9A-Fa-f]{64}$/.test(k)) return {};
  if (k.length < 8) return { 'internet.wwan.key': { code: 'too-short', params: { count: k.length } } };
  if (k.length > 63) return { 'internet.wwan.key': { code: 'too-long', params: { count: k.length } } };
  return {};
}

/** Every client-side problem of the section, plus `internet.mode` `no-port` when a needed port is missing. */
export function internetErrors(
  v: WizardInternet,
  roles: PortRoles,
  saved: Partial<Record<WiredId, string>> = {},
): InternetErrors {
  let out: InternetErrors = {};
  for (const id of needs(v.mode))
    if (!Object.values(roles).includes(id)) out['internet.mode'] ??= { code: 'no-port', params: { id } };
  v.uplinks.forEach((u, i) => (out = { ...out, ...uplinkErrors(u, i, saved[u.interface]) }));
  if (v.mode === 'wwan') out = { ...out, ...wwanErrors(v.wwan) };
  if (v.mode === 'dual' && v.dual) out = { ...out, ...dualErrors(v.dual, v.wwan) };
  // mesh (#250)
  if (v.mode === 'satellite')
    for (const [f, code] of Object.entries(satelliteErrors(v.satellite))) out[f] = { code };
  return out;
}

/** This step's router issues keyed by plan path, or null when the router could not be asked. */
export async function internetIssues(
  base: WizardPlan | null,
  section: Partial<WizardPlan>,
): Promise<InternetErrors | null> {
  if (!base) return null;
  const r = await backend.wizard.validate({ ...base, ...section });
  if (!r.ok) return null;
  const out: InternetErrors = {};
  for (const i of r.data.errors.filter((e: WizardIssue) => e.step === 'internet'))
    out[i.field] ??= { code: i.code, ...(i.params ? { params: i.params } : {}) };
  return out;
}

/**
 * Message for a problem: `setup.internet.error.<field>.<code>` (field without `internet.`, uplink and list
 * indexes, e.g. `pppoe.vlan`, `static.dns`), else `setup.internet.error.<code>`, else a generic one.
 */
export function issueMessage(field: string, issue: FieldIssue): string {
  const sub = field
    .replace(/^internet\./, '')
    .replace(/^uplinks\.\d+\./, '')
    .replace(/\.\d+(?=\.|$)/g, '');
  for (const key of [
    `uplink.error.${sub}.${issue.code}`,
    `setup.internet.error.${sub}.${issue.code}`,
    `setup.internet.error.${issue.code}`,
  ]) {
    const msg = t(key, issue.params);
    if (msg !== key) return msg;
  }
  return t('setup.internet.error.invalid');
}

/** What `wizard stage` writes for the uplinks ("Advanced details"). */
export function preview(v: WizardInternet, ports: Partial<Record<WiredId, PortInfo>>): string {
  const lines = ['/etc/config/network'];
  v.uplinks.forEach((u) => {
    const metric = u.interface === 'wan' ? 10 : 20;
    const dev = ports[u.interface]?.device ?? u.interface;
    const parts = [`config interface '${u.interface}'`];
    if (u.proto === 'pppoe') {
      const vlan = u.pppoe?.vlan;
      parts.push(`option device '${vlan ? `${dev}.${vlan}` : dev}'`, `option proto 'pppoe'`);
      parts.push(`option username '${u.pppoe?.username ?? ''}'`, `option password '••••'`);
    } else if (u.proto === 'static') {
      parts.push(
        `option device '${dev}'`,
        `option proto 'static'`,
        `option ipaddr '${u.static?.address ?? ''}/${u.static?.mask ?? ''}'`,
        `option gateway '${u.static?.gateway ?? ''}'`,
      );
    } else if (providerOf(u)) {
      // #425
      const { vlan } = PROVIDERS[providerOf(u)!];
      parts.push(
        `option device '${vlan ? `${dev}.${vlan}` : dev}'`,
        `option proto '${u.orange ? 'orbo_dhcp' : 'dhcp'}'`,
      );
      if (u.orange) parts.push(`list secretopts '••••'`);
    } else if (u.proto === 'modem')
      parts.push(`option proto 'modemmanager'`, `option apn '${u.modem?.apn ?? ''}'`);
    else parts.push(`option device '${u.vlan ? `${dev}.${u.vlan}` : dev}'`, `option proto 'dhcp'`);
    parts.push(`option metric '${metric}'`);
    lines.push(parts.join('  '));
  });
  if (v.mode === 'dual' && v.dual) {
    const d = v.dual;
    const name = (m: WizardDual['members'][number]) => `${m.interface}_m${m.metric}_w${m.weight}`;
    const policy = d.policy === 'balance' ? 'balanced' : 'failover';
    lines.push('/etc/config/mwan3');
    lines.push(
      `config policy '${policy}'  list use_member ${d.members.map((m) => `'${name(m)}'`).join(' ')}`,
    );
    for (const m of d.members)
      lines.push(
        `config interface '${m.interface}'  list track_ip ${d.track_ip.map((ip) => `'${ip}'`).join(' ')}  option interval '${d.interval}'  option down '${d.down}'`,
      );
    for (const m of d.members)
      lines.push(
        `config member '${name(m)}'  option interface '${m.interface}'  option metric '${m.metric}'  option weight '${m.weight}'`,
      );
  }
  if (v.wwan && (v.mode === 'wwan' || v.wwan.backup)) {
    lines.push('/etc/config/wireless');
    lines.push(
      `config wifi-iface 'wwan'  option device '${v.wwan.radio}'  option mode 'sta'  option ssid '${v.wwan.ssid}'  option network 'wwan'`,
    );
    lines.push(`/etc/config/network\nconfig interface 'wwan'  option proto 'dhcp'  option metric '30'`);
    // bridge mode (#232)
    if (v.mode === 'wwan' && v.wwan.bridge) {
      lines.push(
        `config interface 'relay'  option proto 'relay'  list network 'lan'  list network 'wwan'  option forward_dhcp '1'  option forward_bcast '1'`,
      );
      lines.push(`/etc/config/dhcp\nconfig dhcp 'lan'  option ignore '1'`);
    }
  }
  return lines.join('\n');
}
