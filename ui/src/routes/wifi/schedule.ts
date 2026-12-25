// Wi-Fi schedules (#360): hours and days when a network is off, `wifi_schedule` sections of /etc/config/orbo
// (docs/api.md › orbo.wifischedule). Pure: reading, the change ops, and whether a schedule leaves the house
// without Home Wi-Fi. The router's own reading is router/lib/orbo/wifischedule.uc.
import type { ChangeOp, ParentalDay } from '$api';
import { list, Ops, opt, type Configs } from '../internet/ops';
import { DAYS, minutesOf } from '../parental/model';
import type { WifiNet } from './model';

const TYPE = 'wifi_schedule';
const WEEK = 10080;

export interface WifiHours {
  days: ParentalDay[];
  start: string;
  stop: string;
}

export interface WifiSchedule extends WifiHours {
  id: string;
  enabled: boolean;
  /** Access point sections; one of a network's is enough. */
  ifaces: string[];
}

export function readSchedules(cfg: Configs): WifiSchedule[] {
  return Object.values(cfg.orbo ?? {})
    .filter((s) => s['.type'] === TYPE)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0))
    .map((s) => ({
      id: s['.name'],
      enabled: opt(s, 'enabled') !== '0',
      ifaces: list(s, 'iface'),
      days: DAYS.filter((d) => list(s, 'day').includes(d)),
      start: opt(s, 'start') ?? '',
      stop: opt(s, 'stop') ?? '',
    }))
    .filter(
      (s) => s.ifaces.length && s.days.length && minutesOf(s.start) !== null && minutesOf(s.stop) !== null,
    );
}

export const covers = (s: Pick<WifiSchedule, 'ifaces'>, n: WifiNet) =>
  n.ifaces.some((i) => s.ifaces.includes(i.section));

/** Add (no `id`) or change a schedule of network `n`. */
export function scheduleOps(cfg: Configs, n: WifiNet, v: WifiHours, id?: string): ChangeOp[] {
  const o = new Ops(cfg);
  let name = id ?? TYPE;
  for (let k = 2; !id && o.section('orbo', name); k++) name = `${TYPE}_${k}`;
  o.ensure('orbo', TYPE, name, {
    iface: n.ifaces.map((i) => i.section),
    day: DAYS.filter((d) => v.days.includes(d)),
    start: v.start,
    stop: v.stop,
  });
  return o.ops;
}

export function enableOps(cfg: Configs, id: string, on: boolean): ChangeOp[] {
  const o = new Ops(cfg);
  o.set('orbo', id, { enabled: on ? '' : '0' });
  return o.ops;
}

export function deleteOps(cfg: Configs, id: string): ChangeOp[] {
  const o = new Ops(cfg);
  o.remove('orbo', id);
  return o.ops;
}

/** The minutes of the week (Sunday 00:00 first) when these hours turn a network off. */
function offMinutes(hours: WifiHours[]): Set<number> {
  const out = new Set<number>();
  for (const h of hours) {
    const a = minutesOf(h.start);
    const b = minutesOf(h.stop);
    if (a === null || b === null) continue;
    for (const d of h.days)
      for (let m = a; m < (b > a ? b : b + 1440); m++) out.add((DAYS.indexOf(d) * 1440 + m) % WEEK);
  }
  return out;
}

/**
 * Whether these schedules leave a moment of the week without any Home Wi-Fi: Orbo is then reached by cable
 * only (Guests and Smart home are kept out of the router). Networks turned off by hand do not count; `held`
 * are the access points off by schedule now.
 */
export function cutsHome(
  nets: WifiNet[],
  schedules: (WifiHours & Pick<WifiSchedule, 'ifaces' | 'enabled'>)[],
  held: string[],
): boolean {
  const home = nets.filter(
    (n) => n.network === 'lan' && (n.enabled || n.ifaces.some((i) => held.includes(i.section))),
  );
  if (!home.length) return false;
  const off = home.map((n) => offMinutes(schedules.filter((s) => s.enabled && covers(s, n))));
  return [...off[0]!].some((m) => off.every((x) => x.has(m)));
}
