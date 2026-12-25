// Local names (#361): names given to addresses on the network, as dnsmasq `domain` (name → address) and
// `cname` (name → other name) sections of /etc/config/dhcp. Pure, like model.ts: reads the configs and the
// leases, checks a form and answers UCI ops for `orbo.apply stage`.
//
// How dnsmasq sees them (OpenWrt's dnsmasq.init): `domain` goes to a hosts file, where a name without a dot
// also answers with the local domain when `expandhosts` is on; `cname` is `--cname=<name>,<target>`, used as
// written, and only answers when dnsmasq itself knows the target. Sections made in LuCI are shown too; only
// the options a change is about are written, and the ones the form cannot hold are read-only.
import type { ChangeOp, Client, DhcpLease, UciSection } from '$api';
import { isLocalDomain, localDomain, mainDnsmasq, opt, sectionsOf, type Configs } from './model';

export type NameKind = 'address' | 'alias';

export interface LocalName {
  section: string;
  kind: NameKind;
  /** Full names, lower case ("nas.lan"). One, unless the section was written by hand. */
  names: string[];
  /** Address, or the full target name of an alias. */
  value: string;
  /** False when the form cannot hold it (several names, a wildcard, a broken address). */
  editable: boolean;
}

/** A name dnsmasq answers without a `domain` or `cname` section. */
export interface GivenName {
  name: string;
  ip?: string;
  source: 'router' | 'fixed' | 'lease' | 'record';
  /** False for a fixed address whose device has no lease: dnsmasq does not answer it yet. */
  live: boolean;
}

export interface NameForm {
  name: string;
  kind: NameKind;
  value: string;
}

export type NameErrorCode =
  'name' | 'dots' | 'router' | 'exists' | 'works' | 'taken' | 'address' | 'target' | 'used';
export interface NameError {
  field: 'name' | 'value';
  code: NameErrorCode;
  /** The name it is about (`used`: the alias that needs it). */
  name: string;
  /** `taken`: the address that has it. */
  ip?: string;
}
export type NameCheck = { ok: true; ops: ChangeOp[] } | { ok: false; error: NameError };

const words = (v: UciSection[string]): string[] =>
  (Array.isArray(v) ? v : String(v ?? '').split(/\s+/)).filter(Boolean);

const clean = (s: string) => s.trim().toLowerCase().replace(/\.$/, '');

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;

/** The address in its usual form (IPv6 compressed), or null when no device can have it. */
export function addressOf(s: string): string | null {
  const a = s.trim().toLowerCase();
  if (IPV4.test(a)) {
    const first = Number(a.split('.')[0]);
    return first > 0 && first !== 127 && first < 224 ? a : null;
  }
  if (!/^[0-9a-f:.]+$/.test(a) || !a.includes(':')) return null;
  let v6: string;
  try {
    v6 = new URL(`http://[${a}]/`).hostname.slice(1, -1);
  } catch {
    return null;
  }
  // Unspecified, loopback, IPv4 in IPv6, link-local (needs an interface) and multicast.
  return /^(::1?$|::ffff:|fe[89ab]|ff)/.test(v6) ? null : v6;
}

const isV6 = (ip: string) => ip.includes(':');

/** "nas" → "nas.lan"; a name with a dot is already full. */
const full = (name: string, domain: string) => {
  const n = clean(name);
  return domain && n && !n.includes('.') ? `${n}.${domain}` : n;
};

/** The name as the form shows it: without the local domain. */
export const shortName = (name: string, domain: string) =>
  domain && name.endsWith(`.${domain}`) ? name.slice(0, -domain.length - 1) : name;

/** Names in `domain` and `cname` sections, in config order. */
export function localNames(cfg: Configs): LocalName[] {
  const domain = localDomain(cfg).toLowerCase();
  const out: LocalName[] = [];
  for (const s of sectionsOf(cfg.dhcp)) {
    const kind = s['.type'] === 'domain' ? 'address' : s['.type'] === 'cname' ? 'alias' : null;
    if (!kind) continue;
    const raw = words(kind === 'address' ? s.name : s.cname);
    const values = words(kind === 'address' ? s.ip : s.target);
    const text = values.join(' ');
    if (!raw.length && !text) continue;
    const names = raw.map((n) => full(n, domain));
    const good =
      kind === 'address' ? addressOf(text) : isLocalDomain(full(text, domain)) ? full(text, domain) : null;
    out.push({
      section: s['.name'],
      kind,
      names,
      value: good ?? text,
      editable: names.length === 1 && isLocalDomain(names[0]!) && good !== null,
    });
  }
  return out;
}

/** Names answered without a section of their own: the router, fixed addresses, DHCP leases, host records. */
export function givenNames(cfg: Configs, leases: DhcpLease[]): GivenName[] {
  const domain = localDomain(cfg).toLowerCase();
  const out: GivenName[] = [];
  const add = (name: string, source: GivenName['source'], ip: string | undefined, live = true) => {
    const n = full(name, domain);
    if (!n) return;
    const same = out.find((o) => o.name === n && o.ip === ip);
    if (same) same.live ||= live;
    else out.push({ name: n, source, live, ...(ip ? { ip } : {}) });
  };
  const ipOf = (s: string | undefined) => (s ? (addressOf(s.replace(/\/\d+$/, '')) ?? undefined) : undefined);

  const hostname = opt(sectionsOf(cfg.system, 'system')[0], 'hostname');
  if (hostname) add(hostname, 'router', undefined);
  for (const h of sectionsOf(cfg.dhcp, 'host')) {
    const name = opt(h, 'name');
    const ip = ipOf(opt(h, 'ip'));
    // Without an address, the name comes with the lease.
    if (name && ip && h.enable !== '0') add(name, 'fixed', ip, h.dns === '1');
  }
  for (const l of leases) {
    const ip = ipOf(l.ipaddr ?? l.ip6addr);
    if (l.hostname && ip) add(l.hostname, 'lease', ip);
  }
  for (const r of sectionsOf(cfg.dhcp, 'hostrecord'))
    for (const n of words(r.name)) for (const ip of words(r.ip)) add(n, 'record', ipOf(ip));
  for (const a of words(mainDnsmasq(cfg)?.address)) {
    const parts = a.split('/');
    for (const n of parts.slice(1, -1)) if (n) add(n, 'record', ipOf(parts.at(-1)));
  }
  return out;
}

/** The full name typed in the form, or why it cannot be used. */
function nameOf(input: string, domain: string): { name: string } | { code: 'name' | 'dots' } {
  const n = clean(input);
  const short = shortName(n, domain);
  if (short === n && n.includes('.')) return { code: 'dots' };
  const name = domain ? `${short}.${domain}` : short;
  return isLocalDomain(short) && isLocalDomain(name) ? { name } : { code: 'name' };
}

/** What the name answers as while it is typed; null when it is not usable yet. */
export function preview(input: string, cfg: Configs): string | null {
  const n = nameOf(input, localDomain(cfg).toLowerCase());
  return 'name' in n ? n.name : null;
}

/** Names an alias can point to: every name with an address. */
export function targets(own: LocalName[], given: GivenName[]): string[] {
  const names = [
    ...own.filter((o) => o.kind === 'address').flatMap((o) => o.names),
    ...given.map((g) => g.name),
  ];
  return [...new Set(names)].filter((n) => isLocalDomain(n)).sort();
}

/** True when the alias points to a name the router has no address for, so it does not answer. */
export const isBroken = (e: LocalName, own: LocalName[], given: GivenName[]) =>
  e.kind === 'alias' &&
  !own.some((o) => o !== e && o.names.includes(e.value)) &&
  !given.some((g) => g.name === e.value);

/** Aliases that stop answering when `e` no longer has its name. */
const orphans = (e: LocalName, own: LocalName[], given: GivenName[]) =>
  own.filter(
    (a) =>
      a.kind === 'alias' &&
      e.names.includes(a.value) &&
      !own.some((o) => o.section !== e.section && o.names.includes(a.value)) &&
      !given.some((g) => g.name === a.value),
  );

/** A free section name, "orbo_name_nas". */
function sectionName(cfg: Configs, short: string): string {
  const base = `orbo_name_${short.replace(/[^a-z0-9]/g, '_')}`;
  let name = base;
  for (let i = 2; cfg.dhcp?.[name]; i++) name = `${base}_${i}`;
  return name;
}

/** Checks the form and builds the ops: a new section, or only what changed in `editing`. */
export function saveName(
  cfg: Configs,
  given: GivenName[],
  form: NameForm,
  editing: LocalName | null = null,
): NameCheck {
  const domain = localDomain(cfg).toLowerCase();
  const own = localNames(cfg);
  const others = own.filter((o) => o.section !== editing?.section);
  const old = editing?.names[0];
  const fail = (field: NameError['field'], code: NameErrorCode, name = '', ip?: string): NameCheck => ({
    ok: false,
    error: { field, code, name, ...(ip ? { ip } : {}) },
  });

  // A name made in LuCI can be outside the local domain: it stays valid as long as it is not renamed.
  const kept = old !== undefined && clean(form.name) === shortName(old, domain);
  const parsed = kept ? { name: old } : nameOf(form.name, domain);
  if ('code' in parsed) return fail('name', parsed.code);
  const { name } = parsed;
  const short = shortName(name, domain);

  const alias = form.kind === 'alias';
  const value = alias ? full(form.value, domain) : addressOf(form.value);
  if (!value) return fail('value', alias ? 'target' : 'address');

  if (short === 'localhost' || given.some((g) => g.source === 'router' && g.name === name))
    return fail('name', 'router', name);
  if (
    others.some(
      (o) => o.names.includes(name) && (alias || o.kind === 'alias' || isV6(o.value) === isV6(value)),
    )
  )
    return fail('name', 'exists', name);
  for (const g of given.filter((x) => x.name === name)) {
    if (alias || !g.ip) return fail('name', 'taken', name, g.ip);
    if (isV6(g.ip) !== isV6(value)) continue;
    if (g.ip !== value) return fail('name', 'taken', name, g.ip);
    // Same name, same address: useful only while the device has no lease (it sets its address itself).
    if (g.live && !editing) return fail('name', 'works', name);
  }
  if (alias && (value === name || !targets(others, given).includes(value))) return fail('value', 'target');

  const main = mainDnsmasq(cfg);
  const written = !alias && domain && main?.expandhosts === '1' && !short.includes('.') ? short : name;
  const [nameKey, valueKey] = alias ? ['cname', 'target'] : ['name', 'ip'];
  if (!editing)
    return {
      ok: true,
      ops: [
        {
          op: 'add',
          config: 'dhcp',
          type: alias ? 'cname' : 'domain',
          name: sectionName(cfg, short),
          values: { [nameKey!]: written, [valueKey!]: value },
        },
      ],
    };

  const values: Record<string, string> = {};
  if (name !== old) values[nameKey!] = written;
  if (value !== editing.value) values[valueKey!] = value;
  const ops: ChangeOp[] = [];
  if (Object.keys(values).length) ops.push({ op: 'set', config: 'dhcp', section: editing.section, values });
  if (name !== old)
    for (const a of orphans(editing, own, given))
      ops.push({ op: 'set', config: 'dhcp', section: a.section, values: { target: name } });
  return { ok: true, ops };
}

/** Removes a name, unless an alias still needs it. */
export function removeName(cfg: Configs, given: GivenName[], entry: LocalName): NameCheck {
  const own = localNames(cfg);
  const e = own.find((o) => o.section === entry.section);
  if (!e) return { ok: true, ops: [] };
  const used = orphans(e, own, given)[0];
  if (used) return { ok: false, error: { field: 'name', code: 'used', name: used.names[0] ?? '' } };
  return { ok: true, ops: [{ op: 'delete', config: 'dhcp', section: e.section }] };
}

/** "Living-room TV" → "living-room-tv". */
export const slug = (s: string) =>
  s
    .normalize('NFD')
    .replace(/[\u0300-\u036f'’]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .slice(0, 40)
    .replace(/^-+|-+$/g, '');

export interface FixedDevice {
  ip: string;
  label: string;
  /** A free name for it; none when its own name already answers or is taken. */
  suggest?: string;
}

/** Devices with a fixed address, with a suggested name when no name was given to the address yet. */
export function fixedDevices(cfg: Configs, given: GivenName[], clients: Client[]): FixedDevice[] {
  const own = localNames(cfg);
  const out = new Map<string, FixedDevice>();
  const used = new Set<string>();
  for (const h of sectionsOf(cfg.dhcp, 'host')) {
    const ip = addressOf(opt(h, 'ip') ?? '');
    if (!ip || h.enable === '0' || out.has(ip)) continue;
    const label = clients.find((c) => (c.fixed_ip ?? c.ipv4) === ip)?.name ?? opt(h, 'name') ?? ip;
    const s = label === ip ? '' : slug(label);
    const free =
      s &&
      !used.has(s) &&
      !own.some((o) => o.value === ip) &&
      saveName(cfg, given, { name: s, kind: 'address', value: ip }).ok;
    if (free) used.add(s);
    out.set(ip, { ip, label, ...(free ? { suggest: s } : {}) });
  }
  return [...out.values()];
}
