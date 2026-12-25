// wi-fi schedules (#360): `orbo.wifischedule` in the demo, following router/lib/orbo/wifischedule.uc (the
// source of truth, unit-tested there). No cron here: the networks change when the status is asked.
import type { ChangeOp, ParentalDay, UciSection, WifiScheduleState, WifiScheduleStatus } from '../api/types';
import { isClient } from './mesh';
import { DAYS, scheduleState } from './parental';
import { parisOffset } from './runtime';
import type { Configs } from './uci';

/** What the schedule turned off, and the networks kept on until a time (unix seconds), by access point. */
export interface MockWifiSchedule {
  off?: Record<string, boolean>;
  skip?: Record<string, number>;
}

const DAY = 1440;
const WEEK = 7 * DAY;
const list = (v: unknown): string[] => (Array.isArray(v) ? v.map(String) : v ? String(v).split(/\s+/) : []);

interface Net {
  ssid: string;
  network: string;
  aps: UciSection[];
  hours: { days: ParentalDay[]; start: string; stop: string }[];
  any: boolean;
}

function networks(cfg: Configs): Net[] {
  const by = new Map<string, Net>();
  for (const s of Object.values(cfg.wireless ?? {})) {
    if (s['.type'] !== 'wifi-iface' || (s.mode ?? 'ap') !== 'ap') continue;
    const network = list(s.network)[0] ?? '';
    const ssid = String(s.ssid ?? '');
    const k = `${network}|${ssid}`;
    const n = by.get(k) ?? { ssid, network, aps: [], hours: [], any: false };
    n.aps.push(s);
    by.set(k, n);
  }
  for (const s of Object.values(cfg.orbo ?? {})) {
    if (s['.type'] !== 'wifi_schedule') continue;
    for (const n of by.values()) {
      if (!n.aps.some((a) => list(s.iface).includes(a['.name']))) continue;
      n.any = true;
      if (s.enabled !== '0')
        n.hours.push({
          days: DAYS.filter((d) => list(s.day).includes(d)),
          start: String(s.start),
          stop: String(s.stop),
        });
    }
  }
  return [...by.values()];
}

function when(n: Net, now: number) {
  const local = now + parisOffset(now * 1000);
  const x = (((Math.floor(local / 86400) + 4) % 7) * DAY + Math.floor((local % 86400) / 60)) % WEEK;
  const at = (m: number) => {
    const t = now - (local % 60) + m * 60;
    return t + parisOffset(now * 1000) - parisOffset(t * 1000);
  };
  const st = scheduleState(n.hours, x);
  const out: { active: boolean; end?: number; next?: number; skip?: number } = { active: !!st.active };
  if (st.end !== null) out.end = at(st.end);
  if (st.next !== null) out.next = at(st.next);
  if (out.active) out.skip = at(Math.min(st.end ?? DAY, DAY));
  else if (st.next !== null && st.next <= DAY)
    out.skip = at(st.next + Math.min(scheduleState(n.hours, (x + st.next) % WEEK).end ?? DAY, DAY));
  return out;
}

/** guest access (#359): on for a running pass; off since one expired, only a person turns it on again. */
const passing = (cfg: Configs, n: Net) =>
  !!cfg.orbo?.guest_pass?.id && n.aps.some((a) => list(cfg.orbo!.guest_pass!.iface).includes(a['.name']));
const expired = (cfg: Configs, n: Net) =>
  n.network === 'guest' && cfg.orbo?.guest_pass?.off === '1' && n.aps.every((a) => a.disabled === '1');

const skipOf = (s: MockWifiSchedule, n: Net, now: number) =>
  Math.max(0, ...n.aps.map((a) => s.skip?.[a['.name']] ?? 0).filter((t) => t > now));

/** One run of the router's cron job on the committed config: the ops to commit, `s` updated. */
export function tick(s: MockWifiSchedule, cfg: Configs, t: number): ChangeOp[] {
  const now = Math.floor(t / 1000);
  const ops: ChangeOp[] = [];
  const off = (s.off ??= {});
  for (const n of networks(cfg)) {
    const w = when(n, now);
    const pass = passing(cfg, n);
    if (expired(cfg, n)) for (const a of n.aps) delete off[a['.name']];
    for (const a of n.aps) {
      if (!off[a['.name']] || a.disabled === '1') continue;
      delete off[a['.name']];
      if (w.active && !pass) for (const b of n.aps) (s.skip ??= {})[b['.name']] = w.skip!;
    }
    const want = w.active && !pass && !isClient(cfg) && !skipOf(s, n, now);
    for (const a of n.aps) {
      const name = a['.name'];
      if (want ? a.disabled === '1' : !off[name]) continue;
      if (want) off[name] = true;
      else delete off[name];
      ops.push({ op: 'set', config: 'wireless', section: name, values: { disabled: want ? '1' : '' } });
    }
  }
  return ops;
}

export function status(s: MockWifiSchedule, cfg: Configs, t: number): WifiScheduleStatus {
  const now = Math.floor(t / 1000);
  const sys = Object.values(cfg.system ?? {}).find((x) => x['.type'] === 'system');
  return {
    now,
    zonename: String(sys?.zonename ?? 'UTC'),
    clock: true,
    follower: isClient(cfg),
    networks: networks(cfg)
      .filter((n) => n.any)
      .map((n): WifiScheduleState => {
        const { skip, ...w } = when(n, now);
        const skipped = skipOf(s, n, now);
        return {
          ssid: n.ssid,
          network: n.network,
          ifaces: n.aps.map((a) => a['.name']),
          backhaul: false,
          pass: passing(cfg, n),
          off: n.aps.some((a) => s.off?.[a['.name']] && a.disabled === '1'),
          busy: false,
          ...w,
          ...(skipped ? { skipped } : skip ? { skip } : {}),
        };
      }),
  };
}

/** Null when done, else what is wrong. */
export function override(
  s: MockWifiSchedule,
  cfg: Configs,
  iface: string,
  on: boolean,
  t: number,
): { kind: 'not-found' | 'invalid'; fields: Record<string, string> } | null {
  const n = networks(cfg).find((x) => x.any && x.aps.some((a) => a['.name'] === iface));
  if (!n) return { kind: 'not-found', fields: { iface: 'not-found' } };
  if (isClient(cfg)) return { kind: 'invalid', fields: { role: 'not-allowed' } };
  const { skip } = when(n, Math.floor(t / 1000));
  if (on && !skip) return { kind: 'invalid', fields: { iface: 'bad-value' } };
  for (const a of n.aps) {
    if (on) (s.skip ??= {})[a['.name']] = skip!;
    else delete s.skip?.[a['.name']];
  }
  return null;
}
