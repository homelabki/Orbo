// Dashboard (#36): plain-language status, live WAN throughput, router health and the pieces of the
// overview cards. Pure, no Svelte.
import type {
  Client,
  DeviceStatus,
  PortInfo,
  RouterEvent,
  SystemInfo,
  TrafficSeries,
  UciConfig,
  WanOverview,
  WanStatus,
} from '$api';
import { t } from '$i18n';

export type Tone = 'success' | 'warning' | 'danger' | 'neutral' | 'info';

export const uplinkName = (u: WanStatus) => u.name || t(`internet.uplink.${u.interface}`);

const online = (u: WanStatus) => u.up && u.mwan3 !== 'offline' && u.mwan3 !== 'disabled';

/**
 * A wired uplink that is down because no cable is plugged into its port, from `ports.list` (#199).
 * False when the ports are unknown or the uplink is not wired.
 */
export function unplugged(u: WanStatus, ports?: PortInfo[]): boolean {
  if (u.up || u.interface === 'wwan' || u.proto === 'modem' || !u.device || !ports) return false;
  const dev = u.device.split('.')[0];
  return ports.find((p) => p.device === dev)?.carrier === false;
}

/**
 * Badge of one uplink: online, standby, offline, no cable or not in use. An uplink mwan3 does not use
 * (the setup chose another one, e.g. the Wi-Fi uplink) is neutral, never red: the internet is not down
 * because of it (#199).
 */
export function uplinkState(u: WanStatus, ports?: PortInfo[]): { tone: Tone; key: string } {
  const cable = unplugged(u, ports);
  if (u.mwan3 === 'disabled')
    return { tone: 'neutral', key: cable ? 'internet.state.unplugged' : 'internet.state.disabled' };
  if (!u.up || u.mwan3 === 'offline')
    return { tone: 'danger', key: cable ? 'internet.state.unplugged' : 'internet.state.offline' };
  if (u.mwan3 === 'standby') return { tone: 'warning', key: 'internet.state.standby' };
  return { tone: 'success', key: 'internet.state.online' };
}

/** Uplinks carrying traffic now (online and not standby). */
export const activeUplinks = (ov: WanOverview) =>
  ov.uplinks.filter((u) => online(u) && u.mwan3 !== 'standby');

export interface Summary {
  tone: Tone;
  badge: string;
  title: string;
  text: string;
}

/** The status sentence at the top. */
export function summary(
  ov: WanOverview | undefined,
  clients: Client[] | undefined,
  alerts: RouterEvent[] = [],
): Summary {
  const n = clients?.filter((c) => c.online).length;
  const devices =
    n === undefined ? '' : n === 1 ? t('dashboard.status.devicesOne') : t('dashboard.status.devices', { n });
  const join = (...s: string[]) => s.filter(Boolean).join(' ');
  if (!ov)
    return {
      tone: 'neutral',
      badge: t('dashboard.status.checking'),
      title: t('dashboard.status.checkingTitle'),
      text: devices,
    };
  const active = activeUplinks(ov);
  const standby = ov.uplinks.filter((u) => online(u) && u.mwan3 === 'standby');
  const down = ov.uplinks.filter((u) => !online(u) && u.mwan3 !== 'disabled');
  if (!active.length && !standby.length) {
    return {
      tone: 'danger',
      badge: t('dashboard.status.offlineBadge'),
      title: t('dashboard.status.offlineTitle'),
      text: join(t('dashboard.status.offlineText'), devices),
    };
  }
  const names = (us: WanStatus[]) => us.map(uplinkName).join(t('dashboard.status.and'));
  if (down.length) {
    const on = active.length ? active : standby;
    return {
      tone: 'warning',
      badge: t('dashboard.status.degradedBadge'),
      title: t('dashboard.status.degradedTitle'),
      text: join(t('dashboard.status.degradedText', { down: names(down), on: names(on) }), devices),
    };
  }
  const internet = standby.length
    ? t('dashboard.status.upBackup', { on: names(active), backup: names(standby) })
    : t('dashboard.status.up', { on: names(active) });
  const warn = alerts.some((a) => a.severity === 'error');
  return {
    tone: warn ? 'warning' : 'success',
    badge: warn ? t('dashboard.status.attentionBadge') : t('dashboard.status.okBadge'),
    title: warn ? t('dashboard.status.attentionTitle') : t('dashboard.status.okTitle'),
    text: join(internet, devices),
  };
}

// ── live throughput ───────────────────────────────────────────────────────

/** WAN throughput from `network.device status` byte counters between two polls (rx on WAN = download). */
export class RateMeter {
  #last: { at: number; down: number; up: number } | null = null;
  #devices = '';

  /** `now` in ms. Returns bit/s, or null until two readings of the same devices. */
  update(
    devices: Record<string, DeviceStatus>,
    wan: string[],
    now: number,
  ): { down: number; up: number } | null {
    let down = 0,
      up = 0;
    for (const d of wan) {
      const s = devices[d]?.statistics;
      if (!s) continue;
      down += s.rx_bytes;
      up += s.tx_bytes;
    }
    const key = [...wan].sort().join(',');
    const prev = this.#last;
    const same = key === this.#devices;
    this.#last = { at: now, down, up };
    this.#devices = key;
    if (!prev || !same || now <= prev.at || down < prev.down || up < prev.up) return null;
    const dt = (now - prev.at) / 1000;
    return { down: ((down - prev.down) * 8) / dt, up: ((up - prev.up) * 8) / dt };
  }
}

/** "312 Mbps", "4.2 Mbps", "850 kbps" from bit/s. */
export function bits(bps: number): string {
  if (bps >= 1e9) return t('dashboard.gbps', { n: +(bps / 1e9).toFixed(bps >= 1e10 ? 0 : 1) });
  if (bps >= 1e7) return t('dashboard.mbps', { n: Math.round(bps / 1e6) });
  if (bps >= 1e6) return t('dashboard.mbps', { n: (bps / 1e6).toFixed(1) });
  return t('dashboard.kbps', { n: Math.round(bps / 1e3) });
}

/** Mbit/s per bucket of a traffic series. The running last bucket is scaled to the part already elapsed. */
export function seriesMbps(s: TrafficSeries, now: number): { down: number[]; up: number[] } {
  const last = s.start + (s.down.length - 1) * s.step;
  const elapsed = Math.min(s.step, Math.max(1, now - last));
  const conv = (b: number, i: number, arr: number[]) =>
    (b * 8) / (i === arr.length - 1 ? elapsed : s.step) / 1e6;
  return { down: s.down.map(conv), up: s.up.map(conv) };
}

/** Five time labels under the hour chart, the last one "now". */
export function hourLabels(s: TrafficSeries): string[] {
  const span = (s.down.length - 1) * s.step;
  return [0, 0.25, 0.5, 0.75]
    .map((f) =>
      new Date((s.start + Math.round(span * f)) * 1000).toLocaleTimeString([], {
        hour: '2-digit',
        minute: '2-digit',
        hour12: false,
      }),
    )
    .concat(t('dashboard.now'));
}

// ── durations, ports, health ───────────────────────────────────────────────

/** "12 d 4 h", "3 h 5 min", "4 min". */
export function duration(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  const d = Math.floor(s / 86400);
  const h = Math.floor((s % 86400) / 3600);
  const m = Math.floor((s % 3600) / 60);
  if (d) return t('internet.duration.dh', { d, h });
  if (h) return t('internet.duration.hm', { h, m });
  return t('internet.duration.m', { m });
}

/** "1 Gbps", "2.5 Gbps", "100 Mbps". */
export function linkSpeed(mbit: number | undefined): string {
  if (!mbit) return '';
  return mbit >= 1000
    ? t('dashboard.gbps', { n: +(mbit / 1000).toFixed(1) })
    : t('dashboard.mbps', { n: mbit });
}

/** What is plugged in, by use. */
export function portUse(p: PortInfo): string {
  if (p.name) return p.devices > 1 ? t('dashboard.ports.named', { name: p.name, n: p.devices }) : p.name;
  if (!p.carrier) return t('dashboard.ports.empty');
  return p.devices > 1 ? t('dashboard.ports.devices', { n: p.devices }) : t('dashboard.ports.plugged');
}

export interface Health {
  load: number;
  loadKey: 'relaxed' | 'busy' | 'heavy';
  memPct: number;
  memUsed: number;
  memTotal: number;
  storagePct?: number;
  storageFree?: number;
  uptime: number;
  since: number;
}

/** Router health from `system info`. Load is the 1-minute average; memory counts what is not available. */
export function health(i: SystemInfo): Health {
  const load = i.load[0] / 65536;
  const avail = i.memory.available ?? i.memory.free + (i.memory.buffered ?? 0) + (i.memory.cached ?? 0);
  const used = Math.max(0, i.memory.total - avail);
  return {
    load,
    loadKey: load < 1 ? 'relaxed' : load < 2 ? 'busy' : 'heavy',
    memPct: i.memory.total ? Math.round((used / i.memory.total) * 100) : 0,
    memUsed: used,
    memTotal: i.memory.total,
    ...(i.root?.total
      ? { storagePct: Math.round((i.root.used / i.root.total) * 100), storageFree: i.root.avail * 1024 }
      : {}),
    uptime: i.uptime,
    since: i.localtime - i.uptime,
  };
}

/** "210 MB" (binary megabytes, like `free`). */
export const mib = (bytes: number) => t('dashboard.mb', { n: Math.round(bytes / 1048576) });

// ── Wi-Fi, events ─────────────────────────────────────────────────────────

/** The guest Wi-Fi interfaces (wifi-iface on network `guest`), with their SSID and whether they are on. */
export function guestWifi(
  w: UciConfig | undefined,
): { sections: string[]; ssid?: string; on: boolean } | null {
  const s = Object.values(w ?? {}).filter((x) => {
    if (x['.type'] !== 'wifi-iface' || x.mode === 'sta') return false;
    const nets = Array.isArray(x.network) ? x.network : String(x.network ?? '').split(/\s+/);
    return nets.includes('guest');
  });
  if (!s.length) return null;
  return {
    sections: s.map((x) => x['.name']),
    ...(typeof s[0]!.ssid === 'string' ? { ssid: s[0]!.ssid } : {}),
    on: s.some((x) => x.disabled !== '1'),
  };
}

const TAG: Record<string, string> = {
  'wan-failover': 'dashboard.alert.wan',
  interface: 'dashboard.alert.wan',
  update: 'dashboard.alert.update',
  dhcp: 'dashboard.alert.new',
  device: 'dashboard.alert.device',
  apply: 'dashboard.alert.apply',
  system: 'dashboard.alert.system',
  'firewall-block': 'dashboard.alert.firewall',
};
export const alertTag = (e: RouterEvent) => t(TAG[e.type] ?? 'dashboard.alert.system');
export const alertTone = (e: RouterEvent): Tone =>
  e.severity === 'error'
    ? 'danger'
    : e.severity === 'warning'
      ? 'warning'
      : e.severity === 'success'
        ? 'success'
        : 'info';

/** "Today, 09:12", "Yesterday", "14 Nov". Seconds. */
export function when(ts: number, now: number): string {
  const d = new Date(ts * 1000);
  const today = new Date(now * 1000);
  const time = d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hour12: false });
  if (d.toDateString() === today.toDateString()) return t('dashboard.today', { time });
  const y = new Date(today);
  y.setDate(y.getDate() - 1);
  if (d.toDateString() === y.toDateString()) return t('dashboard.yesterday', { time });
  return d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
}

/** Text of an event, with interface names by use ("Fiber went down…"). */
export function eventText(e: RouterEvent, ov?: WanOverview): string {
  const iface = String(e.params.iface ?? '');
  const u = ov?.uplinks.find((x) => x.interface === iface);
  return t(e.key, { ...e.params, ...(iface ? { iface: u ? uplinkName(u) : iface } : {}) });
}

/** "1,204" */
export const count = (n: number) => n.toLocaleString('en-US');
