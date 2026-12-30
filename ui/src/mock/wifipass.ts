// Wi-Fi passwords (#392): `orbo.wifipass` in the demo, following router/lib/orbo/wifipass.uc (the source of truth,
// unit-tested there). The files hostapd reads are kept in the demo's state; every radio can lead elsewhere.
import type {
  ChangeOp,
  UciSection,
  WifiPassInput,
  WifiPassNetwork,
  WifiPassStatus,
  WifiPassTarget,
} from '../api/types';
import { password } from './guestpass';
import { isClient } from './mesh';
import type { Configs } from './uci';
import { Ops } from './wizard';

interface Entry {
  id: string;
  to?: WifiPassTarget;
  key: string;
}
/** Path → passwords. */
export type MockWifiPass = Record<string, Entry[]>;

const NETS: WifiPassTarget[] = ['lan', 'guest', 'iot'];
const VLAN = { lan: ['h', '101'], guest: ['g', '102'], iot: ['s', '103'] } as const;
const MAX = 32;

const hex = (n: number) =>
  [...crypto.getRandomValues(new Uint8Array(n))].map((b) => b.toString(16).padStart(2, '0')).join('');
const listOf = (v: unknown): string[] => (Array.isArray(v) ? (v as string[]) : v ? [String(v)] : []);

interface Group {
  network: WifiPassTarget;
  ssid: string;
  aps: UciSection[];
}

function groups(cfg: Configs): Group[] {
  const out = new Map<string, Group>();
  for (const s of Object.values(cfg.wireless ?? {})) {
    const network = listOf(s.network)[0] as WifiPassTarget;
    if (s['.type'] !== 'wifi-iface' || (s.mode ?? 'ap') !== 'ap' || !NETS.includes(network) || !s.ssid)
      continue;
    const k = `${network}|${String(s.ssid)}`;
    if (!out.has(k)) out.set(k, { network, ssid: String(s.ssid), aps: [] });
    out.get(k)!.aps.push(s);
  }
  return [...out.values()];
}

const able = (cfg: Configs, g: Group) => g.aps.filter((s) => cfg.wireless?.[String(s.device)]?.band !== '6g');
const fileOf = (cfg: Configs, g: Group) =>
  able(cfg, g)
    .map((s) => s.wpa_psk_file as string | undefined)
    .find((f) => f);

function reasonOf(cfg: Configs, g: Group): WifiPassNetwork['reason'] {
  if (!able(cfg, g).length) return '6g';
  if (g.aps.some((s) => (s.encryption ?? 'none') === 'none')) return 'open';
  return undefined;
}

function targets(cfg: Configs, g: Group): NonNullable<WifiPassNetwork['targets']> {
  const of = (n: WifiPassTarget) =>
    n === g.network || String(cfg.network?.[n]?.device ?? '').startsWith('br-') ? 'ok' : 'no-network';
  return { lan: of('lan'), guest: of('guest'), iot: of('iot') };
}

export function status(files: MockWifiPass, cfg: Configs): WifiPassStatus {
  const out: WifiPassStatus = { ready: !isClient(cfg), max: MAX, networks: [], passwords: [] };
  if (!out.ready) out.reason = 'follower';
  const seen = new Set<string>();
  for (const g of groups(cfg)) {
    const entries = files[fileOf(cfg, g) ?? ''] ?? [];
    const reason = reasonOf(cfg, g);
    const section = g.aps[0]!['.name'];
    out.networks.push({
      section,
      ssid: g.ssid,
      network: g.network,
      ...(reason ? { reason } : { targets: targets(cfg, g) }),
      wpa2: able(cfg, g).every((s) => s.encryption === 'psk2'),
      roaming: g.aps.some((s) => s.ieee80211r === '1'),
      six: able(cfg, g).length < g.aps.length,
      passwords: entries.length,
      away: entries.some((e) => e.to),
    });
    for (const e of entries) {
      const s = cfg.orbo?.[`wifi_pass_${e.id}`];
      const aps = able(cfg, g).filter((x) => x.wpa_psk_file);
      seen.add(e.id);
      out.passwords.push({
        id: e.id,
        name: String(s?.name ?? e.id),
        ssid: g.ssid,
        section,
        to: e.to ?? g.network,
        added: Number(s?.added ?? 0),
        state: aps.some((x) => x.encryption !== 'psk2')
          ? 'security'
          : e.to && !cfg.network?.[e.to]
            ? 'network'
            : e.to && aps.some((x) => x.ieee80211r === '1')
              ? 'roaming'
              : aps.every((x) => x.disabled === '1' || cfg.wireless?.[String(x.device)]?.disabled === '1')
                ? 'off'
                : 'ok',
      });
    }
  }
  for (const s of Object.values(cfg.orbo ?? {}))
    if (s['.type'] === 'wifi_pass' && !seen.has(s['.name'].slice(10)))
      out.passwords.push({
        id: s['.name'].slice(10),
        name: String(s.name ?? ''),
        ssid: String(s.ssid ?? ''),
        to: s.to as WifiPassTarget,
        added: Number(s.added ?? 0),
        state: 'lost',
      });
  return out;
}

export type Staged = { ops: ChangeOp[]; label: string } | { fields: Record<string, string> };

/** `live`: the config in use; a password being revoked cannot be used again at once. */
export function add(files: MockWifiPass, cfg: Configs, live: Configs, a: WifiPassInput, now: number): Staged {
  const at = (c: Configs) => groups(c).find((x) => x.aps.some((s) => s['.name'] === a.section));
  const g = at(cfg);
  const g0 = at(live);
  const name = (a.name ?? '').trim();
  const fields: Record<string, string> = {};
  const passes = Object.values(cfg.orbo ?? {}).filter((s) => s['.type'] === 'wifi_pass');
  const entries = (g && files[fileOf(cfg, g) ?? '']) ?? [];
  const old = (g0 && files[fileOf(live, g0) ?? '']) ?? [];
  if (isClient(cfg)) fields.role = 'not-allowed';
  if (!g) fields.section = 'not-found';
  else if (reasonOf(cfg, g)) fields.section = reasonOf(cfg, g)!;
  if (!name) fields.name = 'required';
  else if (name.length > 64) fields.name = 'bad-value';
  else if (passes.some((s) => s.name === name)) fields.name = 'exists';
  if (!NETS.includes(a.to)) fields.to = a.to ? 'bad-value' : 'required';
  else if (g && !fields.section && targets(cfg, g)[a.to] !== 'ok') fields.to = targets(cfg, g)[a.to];
  if (a.key) {
    if (!/^[!-~]{8,63}$/.test(a.key)) fields.key = 'bad-value';
    else if (g?.aps.some((s) => s.key === a.key) || [...entries, ...old].some((e) => e.key === a.key))
      fields.key = 'exists';
  }
  if (passes.length >= MAX) fields.passwords = 'too-many';
  if (!g || Object.keys(fields).length) return { fields };

  const away = a.to !== g.network;
  const id = hex(4);
  const path = `/etc/orbo-wifi-${hex(8)}.psk`;
  files[path] = [...entries, { id, ...(away ? { to: a.to } : {}), key: a.key || password() }];
  const o = new Ops(cfg);
  const noFt = { ieee80211r: '', ft_over_ds: '', ft_psk_generate_local: '' };
  for (const s of g.aps) {
    const two = able(cfg, g).includes(s);
    o.set('wireless', s['.name'], {
      ...(two ? { wpa_psk_file: path, encryption: 'psk2' } : {}),
      ...(away ? noFt : two && s.ieee80211r === '1' ? { ft_psk_generate_local: '1' } : {}),
    });
  }
  if (away)
    for (const n of NETS)
      if (n !== g.network && targets(cfg, g)[n] === 'ok')
        o.ensure('wireless', 'wifi-vlan', `orbo_vlan_${n}`, {
          name: VLAN[n][0],
          vid: VLAN[n][1],
          network: n,
          iface: [
            ...new Set([
              ...listOf(cfg.wireless?.[`orbo_vlan_${n}`]?.iface),
              ...able(cfg, g).map((s) => s['.name']),
            ]),
          ],
        });
  o.ensure('orbo', 'wifi_pass', `wifi_pass_${id}`, { name, to: a.to, ssid: g.ssid, added: `${now}` });
  return { ops: o.ops, label: `Wi-Fi password: ${name}` };
}

function find(files: MockWifiPass, cfg: Configs, id: string) {
  for (const g of groups(cfg)) {
    const entries = files[fileOf(cfg, g) ?? ''] ?? [];
    const e = entries.find((x) => x.id === id);
    if (e) return { g, entries, e };
  }
  return undefined;
}

export function show(files: MockWifiPass, cfg: Configs, id: string) {
  const at = find(files, cfg, id);
  return at && { id, ssid: at.g.ssid, password: at.e.key };
}

/** Undefined: no such password. */
export function revoke(files: MockWifiPass, cfg: Configs, id: string): Staged | undefined {
  const at = find(files, cfg, id);
  const s = cfg.orbo?.[`wifi_pass_${id}`];
  if (!at && !s) return undefined;
  if (isClient(cfg)) return { fields: { role: 'not-allowed' } };
  const rest = at?.entries.filter((e) => e.id !== id) ?? [];
  const path = rest.length ? `/etc/orbo-wifi-${hex(8)}.psk` : '';
  if (path) files[path] = rest;
  const o = new Ops(cfg);
  for (const x of at?.g.aps ?? []) if (x.wpa_psk_file) o.set('wireless', x['.name'], { wpa_psk_file: path });
  o.remove('orbo', `wifi_pass_${id}`);
  return { ops: o.ops, label: `Wi-Fi password revoked: ${String(s?.name ?? id)}` };
}
