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

/** Badge of one uplink: online, standby, offline or off. */
export function uplinkState(u: WanStatus): { tone: Tone; key: string } {
  if (u.mwan3 === 'disabled') return { tone: 'neutral', key: 'internet.state.disabled' };
  if (!u.up || u.mwan3 === 'offline') return { tone: 'danger', key: 'internet.state.offline' };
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

/** A share of a whole, in bytes. */
export interface Usage {
  used: number;
  total: number;
  /** What is left (for a disk: what a user can still write). */
  free: number;
  /** 0-100, rounded. */
  pct: number;
}

export interface Health {
  load: number;
  loadKey: 'relaxed' | 'busy' | 'heavy';
  memPct: number;
  memUsed: number;
  memTotal: number;
  /** Memory like LuCI's Status › Overview, in bytes. `swap` only when the router has some. */
  memory: { total: number; available: number; used: number; buffered: number; cached: number; swap?: Usage };
  /** Root (the overlay you can write to) and /tmp (RAM), when `system info` reports them. */
  disks: ({ key: 'root' | 'tmp' } & Usage)[];
  /** The Storage tile: root, or /tmp when root is not reported (initramfs). */
  storagePct?: number;
  storageFree?: number;
  uptime: number;
  since: number;
}

const usage = (used: number, total: number, free: number): Usage => ({
  used,
  total,
  free,
  pct: total ? Math.min(100, Math.round((used / total) * 100)) : 0,
});
const n = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : 0);

/**
 * Router health from `system info`. Load is the 1-minute average; memory counts what is not available.
 * Memory and swap are bytes, `root` and `tmp` KiB (procd). Missing fields read as 0 so the tiles never stay empty.
 */
export function health(i: SystemInfo): Health {
  const load = n(i.load?.[0]) / 65536;
  const m = i.memory ?? ({} as Partial<SystemInfo['memory']>);
  const total = n(m.total);
  const buffered = n(m.buffered);
  const cached = n(m.cached);
  const avail = Math.min(total, m.available ?? n(m.free) + buffered + cached);
  const used = Math.max(0, total - avail);
  const swapTotal = n(i.swap?.total);
  const disks = (['root', 'tmp'] as const).flatMap((key) => {
    const d = i[key];
    const dt = n(d?.total);
    if (!d || !dt) return [];
    const du = n(d.used) || Math.max(0, dt - n(d.free));
    return [{ key, ...usage(du * 1024, dt * 1024, n(d.avail ?? d.free) * 1024) }];
  });
  const storage = disks[0];
  return {
    load,
    loadKey: load < 1 ? 'relaxed' : load < 2 ? 'busy' : 'heavy',
    memPct: usage(used, total, avail).pct,
    memUsed: used,
    memTotal: total,
    memory: {
      total,
      available: avail,
      used,
      buffered,
      cached,
      ...(swapTotal
        ? { swap: usage(Math.max(0, swapTotal - n(i.swap?.free)), swapTotal, n(i.swap?.free)) }
        : {}),
    },
    disks,
    ...(storage ? { storagePct: storage.pct, storageFree: storage.free } : {}),
    uptime: n(i.uptime),
    since: n(i.localtime) - n(i.uptime),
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
