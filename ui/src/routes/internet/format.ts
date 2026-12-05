// Plain-language text for the Internet screen: uplink names, durations, speeds, the headline. Pure.
import type { PortInfo, UplinkId, UplinkProto, WanLink, WanOverview, WanStatus } from '$api';
import { t } from '$i18n';
import type { Configs, DualSettings } from './ops';
import { opt } from './ops';
import {
  isDual,
  isOnline as online,
  shownUplinks,
  uplinkState as sharedState,
  type UplinkTone,
} from '$lib/uplinks';

/** Name by use ("Fiber"), else "Internet", "Internet 2" or "Wi-Fi uplink". */
export function uplinkName(id: string, cfg?: Configs, status?: WanOverview): string {
  const named = opt(cfg?.orbo?.[id], 'name') ?? status?.uplinks.find((u) => u.interface === id)?.name;
  return named || t(`internet.uplink.${id}`);
}

export const protoLabel = (p: UplinkProto) => t(`internet.proto.${p}`);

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

const mbps = (bits: number) => (bits >= 1e7 ? Math.round(bits / 1e6) : Math.round(bits / 1e5) / 10);

/** "940 / 320 Mbps" from bit/s. */
export const speed = (s: { down: number; up: number }) =>
  t('internet.speedValue', { down: mbps(s.down), up: mbps(s.up) });

/** Wi-Fi uplink link rate (#292): "867 / 780 Mbps", "780 Mbps" with the sent rate only; '' when none. */
export function linkRate(l: WanLink | undefined): string {
  if (!l?.up && !l?.down) return '';
  if (l.down && l.up) return t('internet.linkRateValue', { down: mbps(l.down), up: mbps(l.up) });
  return t('internet.linkRateUp', { up: mbps((l.up ?? l.down)!) });
}

/** Mbit/s from bytes per `step` seconds. */
export const bucketMbps = (bytes: number, step: number) => (bytes * 8) / step / 1e6;

/** "Fiber", "Fiber and Cable", "Fiber, Cable and Wi-Fi". */
export function joinNames(names: string[]): string {
  if (names.length <= 1) return names[0] ?? '';
  return t('internet.list', { list: names.slice(0, -1).join(', '), last: names.at(-1)! });
}

export type StatusTone = UplinkTone;

/**
 * Badge for an uplink: online, standby (failover backup), offline, or "Not in use" / "No cable" for
 * one that does not carry the Internet now (left out of mwan3, or outside dual WAN another uplink is
 * used): never an outage (#217). The management cards still list every uplink.
 */
export const uplinkState = (u: WanStatus, ov?: WanOverview, ports?: PortInfo[]) => sharedState(u, ports, ov);

const isOnline = (u: WanStatus | undefined) => !!u && online(u);

/** Order of the uplinks: dual-WAN priority first, then the rest as the router lists them. */
export function ordered(ov: WanOverview, dual: DualSettings | null): WanStatus[] {
  const rank = (id: UplinkId) => {
    const i = dual?.members.findIndex((m) => m.interface === id) ?? -1;
    return i < 0 ? 99 : i;
  };
  return [...ov.uplinks].sort((a, b) => rank(a.interface) - rank(b.interface));
}

/** The uplink carrying traffic in failover (or the only one), if any is online. */
export function activeUplink(ov: WanOverview, dual: DualSettings | null): WanStatus | undefined {
  if (!dual || !isDual(ov)) return shownUplinks(ov).find(isOnline);
  return ordered(ov, dual).find(isOnline);
}

/** "Online on Fiber. Cable is ready as a backup." and the line under it. */
export function headline(ov: WanOverview, dual: DualSettings | null, cfg?: Configs) {
  const name = (u: WanStatus) => uplinkName(u.interface, cfg, ov);
  // One Internet outside dual WAN (#217): the uplink in use, wired or Wi-Fi, whatever else is listed.
  const single = !dual || !isDual(ov);
  const online = (single ? shownUplinks(ov) : ordered(ov, dual)).filter(isOnline);
  if (!online.length) return { title: t('internet.head.offline'), body: t('internet.head.offlineBody') };
  if (single)
    return { title: t('internet.head.online', { name: name(online[0]!) }), body: t('internet.head.single') };
  if (dual.policy === 'balance') {
    const names = joinNames(online.map(name));
    return {
      title: t('internet.head.online', { name: names }),
      body: t(online.length > 1 ? 'internet.head.balance' : 'internet.head.balanceOne', { names }),
    };
  }
  const [active, ...backups] = online;
  const primary = name(active!);
  const seconds = dual.health.interval * dual.health.down;
  if (!backups.length)
    return { title: t('internet.head.online', { name: primary }), body: t('internet.head.noBackup') };
  const backup = joinNames(backups.map(name));
  return {
    title: t('internet.head.failover', { name: primary, backup }),
    body: t('internet.head.failoverBody', { name: primary, backup: name(backups[0]!), seconds }),
  };
}

/** Event time: "09:12" today, "Mon 09:12" this week, else "12 Nov 09:12". */
export function eventTime(ts: number, now = Date.now()): string {
  const d = new Date(ts * 1000);
  const time = d.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' });
  const today = new Date(now);
  if (d.toDateString() === today.toDateString()) return time;
  const days = (now - d.getTime()) / 86400000;
  const day =
    days < 6
      ? d.toLocaleDateString('en-GB', { weekday: 'short' })
      : d.toLocaleDateString('en-GB', { day: 'numeric', month: 'short' });
  return `${day} ${time}`;
}
