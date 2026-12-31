// Wi-Fi screen (#44): read the Wi-Fi networks (access points grouped by network and name) and the radios from
// UCI and build the change ops that safe apply stages. Pure (no runes, no backend), so every generator is
// unit-tested.
//
// UCI mapping (the same as the setup wizard's, docs/api.md › orbo.wizard):
// - a Wi-Fi network is the `wifi-iface` sections in `mode ap` with the same `network` and `ssid`, one per
//   radio (band); on/off is `disabled 1` on all of them, `hidden 1` hides the name, `key`/`encryption` are
//   shared, except that 6 GHz needs WPA3 (`sae`) where the others use `sae-mixed` or `psk2`;
// - new access points are named `<network>_<band>` (`orbo_<network>_<band>` when taken);
// - a radio is a `wifi-device`: `channel` (a number or `auto`) and `htmode` (`<family><width>`, the family
//   `HT`/`VHT`/`HE`/`EHT` kept from the current value), `country` on every radio.
// - mesh (#250): fast roaming is `ieee80211r 1`, `ft_over_ds 0` (over the air), `ieee80211k 1` and, when
//   the wpad has it (full or mesh variant), `bss_transition 1` (802.11v). WPA2 networks also get
//   `ft_psk_generate_local 1` (each access point derives the keys itself, nothing exchanged). WPA3 (SAE)
//   cannot: the wifi scripts then set up the key holders from the mobility domain and the password (the
//   same on every access point with the same name and password), so `ft_psk_generate_local` stays unset.
import type { ChangeOp, UciSection, WifiBand, WifiPlanRadio } from '$api';
import { list, Ops, opt, type Configs } from '../internet/ops';

export { uciText } from '../internet/ops';
export type { Configs };

export type Encryption = 'sae-mixed' | 'sae' | 'psk2' | 'none';
export const ENCRYPTIONS: Encryption[] = ['sae-mixed', 'sae', 'psk2', 'none'];
export const BANDS: WifiBand[] = ['2g', '5g', '6g'];

const sections = (cfg: Configs, config: string, type: string): UciSection[] =>
  Object.values(cfg[config] ?? {})
    .filter((s) => s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

export interface Radio {
  section: string;
  band: WifiBand;
  /** Current channel setting: a number as text, or `auto`. */
  channel: string;
  htmode: string;
  width: number;
  txpower?: string;
  country?: string;
  disabled: boolean;
}

export function readRadios(cfg: Configs): Radio[] {
  return sections(cfg, 'wireless', 'wifi-device')
    .map((s) => {
      const band = opt(s, 'band') as WifiBand;
      const htmode = opt(s, 'htmode') ?? '';
      return {
        section: s['.name'],
        band,
        channel: opt(s, 'channel') ?? 'auto',
        htmode,
        width: widthOf(htmode) ?? 20,
        txpower: opt(s, 'txpower'),
        country: opt(s, 'country'),
        disabled: opt(s, 'disabled') === '1',
      };
    })
    .filter((r) => BANDS.includes(r.band))
    .sort((a, b) => BANDS.indexOf(a.band) - BANDS.indexOf(b.band));
}

export const widthOf = (htmode: string): number | undefined => {
  const m = /^(HT|VHT|HE|EHT)(20|40|80|160|320)/.exec(htmode);
  return m ? +m[2]! : undefined;
};

/** Widths a band offers, for the radio's mode family. */
export function widthsFor(r: Pick<Radio, 'band' | 'htmode'>): number[] {
  const fam = /^(HT|VHT|HE|EHT)/.exec(r.htmode)?.[1] ?? (r.band === '2g' ? 'HT' : 'VHT');
  if (r.band === '2g') return [20, 40];
  if (fam === 'HT') return [20, 40];
  if (r.band === '6g') return fam === 'EHT' ? [20, 40, 80, 160, 320] : [20, 40, 80, 160];
  return [20, 40, 80, 160];
}

export function htmodeFor(r: Pick<Radio, 'band' | 'htmode'>, width: number): string {
  const fam = /^(HT|VHT|HE|EHT)/.exec(r.htmode)?.[1] ?? (r.band === '2g' ? 'HT' : 'VHT');
  return `${fam}${width}`;
}

export interface WifiNet {
  /** Stable key: `<network>|<ssid>`. */
  key: string;
  ssid: string;
  /** Local network it joins (`lan`, `guest`, `iot`, …). */
  network: string;
  /** Access point sections, one per band. */
  ifaces: { section: string; radio: string; band?: WifiBand; disabled: boolean }[];
  bands: WifiBand[];
  enabled: boolean;
  encryption: Encryption;
  key_: string;
  hidden: boolean;
  isolate: boolean;
  /** mesh (#250): fast roaming (802.11r) is on. */
  roaming: boolean;
  /** wi-fi passwords (#392): the file with its passwords per device; then it stays WPA2. */
  pskFile?: string;
  /** #392: one of them leads (or led) to another network: no fast roaming, no other band. */
  away?: boolean;
}

/** wi-fi passwords (#392): sections that tie a network's passwords to another network. */
const vlans = (cfg: Configs) =>
  sections(cfg, 'wireless', 'wifi-vlan').filter((s) => s['.name'].startsWith('orbo_vlan_'));

/** #392: takes access points out of them. One without any would apply to every network: removed. */
function leaveVlans(o: Ops, cfg: Configs, gone: string[]) {
  for (const s of vlans(cfg)) {
    const all = list(s, 'iface');
    const left = all.filter((x) => !gone.includes(x));
    if (left.length === all.length) continue;
    if (left.length) o.set('wireless', s['.name'], { iface: left });
    else o.remove('wireless', s['.name']);
  }
}

const ORDER = ['lan', 'guest', 'iot'];

/** Access points grouped by network and name, Home first. */
export function readNets(cfg: Configs): WifiNet[] {
  const radios = new Map(readRadios(cfg).map((r) => [r.section, r]));
  const out = new Map<string, WifiNet>();
  for (const s of sections(cfg, 'wireless', 'wifi-iface')) {
    if (opt(s, 'mode') !== 'ap') continue;
    const ssid = opt(s, 'ssid') ?? '';
    const network = list(s, 'network')[0] ?? '';
    const k = `${network}|${ssid}`;
    const radio = opt(s, 'device') ?? '';
    const band = radios.get(radio)?.band;
    const disabled = opt(s, 'disabled') === '1';
    let n = out.get(k);
    if (!n) {
      const enc = opt(s, 'encryption') ?? 'none';
      n = {
        key: k,
        ssid,
        network,
        ifaces: [],
        bands: [],
        enabled: false,
        encryption: (ENCRYPTIONS as string[]).includes(enc) ? (enc as Encryption) : 'sae-mixed',
        key_: opt(s, 'key') ?? '',
        hidden: opt(s, 'hidden') === '1',
        isolate: opt(s, 'isolate') === '1',
        roaming: opt(s, 'ieee80211r') === '1',
      };
      out.set(k, n);
    }
    // 6 GHz is WPA3 only: the other bands tell the network's real security.
    if (band && band !== '6g' && n.bands.every((b) => b === '6g')) {
      const enc = opt(s, 'encryption') ?? 'none';
      if ((ENCRYPTIONS as string[]).includes(enc)) n.encryption = enc as Encryption;
    }
    const psk = opt(s, 'wpa_psk_file');
    if (psk) {
      n.pskFile ??= psk;
      if (vlans(cfg).some((v) => list(v, 'iface').includes(s['.name']))) n.away = true;
    }
    n.ifaces.push({ section: s['.name'], radio, band, disabled });
    if (band && !n.bands.includes(band)) n.bands.push(band);
    if (!disabled) n.enabled = true;
  }
  const rank = (n: WifiNet) => (ORDER.includes(n.network) ? ORDER.indexOf(n.network) : 9);
  return [...out.values()]
    .map((n) => ({ ...n, bands: n.bands.sort((a, b) => BANDS.indexOf(a) - BANDS.indexOf(b)) }))
    .sort((a, b) => rank(a) - rank(b));
}

/* ── checks ──────────────────────────────────────────────────────────── */

export interface NetSettings {
  ssid: string;
  network: string;
  encryption: Encryption;
  key: string;
  bands: WifiBand[];
  hidden: boolean;
  /** mesh (#250): fast roaming; absent leaves it as it is. */
  roaming?: boolean;
}

/** mesh (#250): what the wpad can do for roaming (`orbo.mesh status` › `wpad`). */
export interface RoamingCaps {
  ft: boolean;
  wnm: boolean;
}

/** mesh (#250): the fast roaming options of an access point, on or off. */
export function roamingValues(
  on: boolean,
  caps?: RoamingCaps,
  encryption?: Encryption,
): Record<string, string> {
  return on
    ? {
        ieee80211r: '1',
        ft_over_ds: '0',
        ft_psk_generate_local: encryption === 'psk2' ? '1' : '',
        ieee80211k: '1',
        bss_transition: caps?.wnm ? '1' : '',
      }
    : { ieee80211r: '', ft_over_ds: '', ft_psk_generate_local: '', ieee80211k: '', bss_transition: '' };
}

export type Errors = Record<string, { code: string; params?: Record<string, string | number> }>;

const bytes = (s: string) => new TextEncoder().encode(s).length;

export function netErrors(v: NetSettings, cfg: Configs, self?: WifiNet): Errors {
  const out: Errors = {};
  const n = bytes(v.ssid);
  if (n < 1) out.ssid = { code: 'required' };
  else if (n > 32) out.ssid = { code: 'too-long', params: { bytes: n } };
  else if (readNets(cfg).some((x) => x.key !== self?.key && x.ssid === v.ssid && x.network !== v.network))
    out.ssid = { code: 'taken' };
  if (v.encryption !== 'none') {
    const k = v.key;
    if (!k) out.key = { code: 'required' };
    else if (!/^[0-9A-Fa-f]{64}$/.test(k)) {
      if (k.length < 8) out.key = { code: 'too-short', params: { count: k.length } };
      else if (k.length > 63) out.key = { code: 'too-long', params: { count: k.length } };
    }
  }
  if (!v.bands.length) out.bands = { code: 'no-band' };
  else if (v.encryption === 'none' && v.bands.includes('6g')) out.bands = { code: 'open-6g' };
  if (!v.network) out.network = { code: 'required' };
  if (v.roaming && v.encryption === 'none') out.roaming = { code: 'open' };
  return out;
}

/* ── ops ─────────────────────────────────────────────────────────────── */

const encFor = (enc: Encryption, band?: WifiBand): Encryption =>
  band === '6g' && enc !== 'none' ? 'sae' : enc;

/** Turn a network on or off on every band. */
export function toggleOps(cfg: Configs, n: WifiNet, on: boolean): ChangeOp[] {
  const o = new Ops(cfg);
  for (const i of n.ifaces) o.set('wireless', i.section, { disabled: on ? '' : '1' });
  // A radio serving an enabled network must be on.
  if (on)
    for (const r of readRadios(cfg))
      if (r.disabled && n.ifaces.some((i) => i.radio === r.section))
        o.set('wireless', r.section, { disabled: '' });
  return o.ops;
}

/**
 * Add (no `n`) or change a Wi-Fi network: name, password, security, bands, hidden, fast roaming (#250:
 * written while on, so 802.11v follows the wpad; turning it off clears the options).
 */
export function netOps(cfg: Configs, v: NetSettings, n?: WifiNet, caps?: RoamingCaps): ChangeOp[] {
  const o = new Ops(cfg);
  const radios = readRadios(cfg);
  const enabled = n ? n.enabled : true;
  const gone: string[] = [];
  for (const band of BANDS) {
    const radio = radios.find((r) => r.band === band);
    const mine = n?.ifaces.filter((i) => i.band === band) ?? [];
    const want = v.bands.includes(band);
    if (!want) {
      for (const i of mine) o.remove('wireless', i.section);
      gone.push(...mine.map((i) => i.section));
      continue;
    }
    if (!radio) continue;
    const values = {
      ssid: v.ssid,
      encryption: encFor(v.encryption, band),
      key: v.encryption === 'none' ? '' : v.key,
      hidden: v.hidden ? '1' : '',
      ...(v.roaming || (v.roaming === false && n?.roaming)
        ? roamingValues(v.roaming, caps, encFor(v.encryption, band))
        : {}),
    };
    if (mine.length) for (const i of mine) o.set('wireless', i.section, { ...values, network: v.network });
    else {
      let name = `${v.network}_${band}`;
      if (o.section('wireless', name)) name = `orbo_${v.network}_${band}`;
      for (let k = 2; o.section('wireless', name); k++) name = `orbo_${v.network}_${band}_${k}`;
      o.ensure('wireless', 'wifi-iface', name, {
        device: radio.section,
        mode: 'ap',
        network: v.network,
        ...values,
        ...(n?.pskFile && band !== '6g' ? { wpa_psk_file: n.pskFile } : {}), // #392
        ...(v.network !== 'lan' ? { isolate: '1' } : {}),
        ...(enabled ? {} : { disabled: '1' }),
      });
      if (radio.disabled && enabled) o.set('wireless', radio.section, { disabled: '' });
    }
  }
  // wi-fi passwords (#392)
  leaveVlans(o, cfg, gone);
  if (n && n.ssid !== v.ssid)
    for (const s of o.sections('orbo', 'wifi_pass'))
      if (opt(s, 'ssid') === n.ssid) o.set('orbo', s['.name'], { ssid: v.ssid });
  return o.ops;
}

export function removeNetOps(cfg: Configs, n: WifiNet): ChangeOp[] {
  const o = new Ops(cfg);
  for (const i of n.ifaces) o.remove('wireless', i.section);
  // Its schedules (#360) too: a later network could get the same section names.
  for (const s of o.sections('orbo', 'wifi_schedule'))
    if (list(s, 'iface').every((i) => n.ifaces.some((x) => x.section === i))) o.remove('orbo', s['.name']);
  // And its passwords (#392).
  leaveVlans(
    o,
    cfg,
    n.ifaces.map((i) => i.section),
  );
  for (const s of o.sections('orbo', 'wifi_pass'))
    if (opt(s, 'ssid') === n.ssid) o.remove('orbo', s['.name']);
  return o.ops;
}

/** Channel (`auto` or a number) and width of one radio. */
export function radioOps(cfg: Configs, r: Radio, channel: string, width: number): ChangeOp[] {
  const o = new Ops(cfg);
  o.set('wireless', r.section, { channel, htmode: htmodeFor(r, width) });
  return o.ops;
}

/** channel plan (#356): what the plan suggests for this router's own radios. */
export function planOps(cfg: Configs, plan: WifiPlanRadio[]): ChangeOp[] {
  const o = new Ops(cfg);
  const radios = readRadios(cfg);
  for (const p of plan) {
    const r = radios.find((x) => x.section === p.radio);
    if (!r || !p.to) continue;
    const { channel, width, power } = p.to;
    o.set('wireless', r.section, {
      ...(channel && width ? { channel: String(channel), htmode: htmodeFor(r, width) } : {}),
      ...(power ? { txpower: String(power) } : {}),
    });
  }
  return o.ops;
}

/** #356: no power of its own: as much as the driver and the country allow. */
export function fullPowerOps(cfg: Configs, r: Radio): ChangeOp[] {
  const o = new Ops(cfg);
  o.set('wireless', r.section, { txpower: '' });
  return o.ops;
}

/** Radio sections, then access points, for "Advanced details". */
export function advancedSections(cfg: Configs) {
  return {
    radios: sections(cfg, 'wireless', 'wifi-device'),
    ifaces: sections(cfg, 'wireless', 'wifi-iface'),
  };
}
