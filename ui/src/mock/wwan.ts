// wwan band (#286) in the mock: `orbo.wan wwanInfo` from the running config and the scan fixture,
// mirroring `wwan_link` in router/lib/orbo/wan.uc (the source of truth, unit-tested there).
import type { UciSection, WifiBand, WwanLink, WwanRadio, WwanScanResult } from '../api/types';
import type { Configs } from './uci';

const BANDS: WifiBand[] = ['2g', '5g', '6g'];
/** The demo station's MAC address. */
export const WWAN_MAC = '02:4F:52:42:4F:57';

const opt = (s: UciSection | undefined, o: string): string | undefined => {
  const v = s?.[o];
  return typeof v === 'string' ? v : undefined;
};

const byIndex = (cfg: Configs, type: string) =>
  Object.values(cfg.wireless ?? {})
    .filter((s) => s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

/** The Wi-Fi uplink now: connected when it is in the running config and its SSID is in range on its band. */
export function wwanLink(cfg: Configs, scan: WwanScanResult[]): WwanLink {
  const radios: WwanRadio[] = [];
  for (const s of byIndex(cfg, 'wifi-device')) {
    const band = opt(s, 'band') as WifiBand;
    if (!BANDS.includes(band)) continue;
    const ch = Number(opt(s, 'channel'));
    const ap = byIndex(cfg, 'wifi-iface')
      .filter((i) => opt(i, 'device') === s['.name'] && opt(i, 'mode') === 'ap' && opt(i, 'disabled') !== '1')
      .map((i) => opt(i, 'ssid'))
      .filter((x): x is string => !!x);
    radios.push({ radio: s['.name'], band, ...(ch > 0 ? { channel: ch } : {}), ap });
  }
  const w = cfg.wireless?.wwan;
  if (!w || opt(w, 'mode') !== 'sta') return { connected: false, radios };
  const radio = opt(w, 'device') ?? '';
  const band = radios.find((r) => r.radio === radio)?.band;
  const out: WwanLink = { connected: false, radio, ...(band ? { band } : {}), radios };
  const ssid = opt(w, 'ssid');
  const seen = scan.find((n) => n.ssid && n.ssid === ssid)?.seen?.find((x) => x.radio === radio);
  if (!seen || !cfg.network?.wwan || opt(cfg.network.wwan, 'disabled') === '1') return out;
  return {
    ...out,
    connected: true,
    ssid,
    bssid: seen.bssid,
    channel: seen.channel,
    signal: seen.signal,
    quality: seen.quality,
    macaddr: WWAN_MAC,
  };
}
