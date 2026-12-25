// channel plan (#356): `orbo.wifisync` plan / planLook / planSend in the demo. The router's plan is computed by
// router/lib/orbo/chanplan.uc (the source of truth, unit-tested there); here, a short list of good channels is
// handed out in turn. Access points answer after 15 s, and apply what they are sent after 20 s.
import type { WifiBand, WifiPlan, WifiPlanChange, WifiPlanRadio, WifiPlanRouter } from '../api/types';
import { channelsOf, isDfs, type MockRadio } from './wifi';

interface MockApRadio {
  radio: string;
  band: WifiBand;
  channel: number;
  width: number;
  power: number;
}

export interface MockWifiPlan {
  /** When the plan was asked for, ms. */
  asked?: number;
  /** Radios of each access point: at first, on the main router's channels. */
  aps?: Record<string, MockApRadio[]>;
  orders?: Record<string, { at: number; radios: ({ radio: string } & WifiPlanChange)[] }>;
}

const TTL = 3_600_000;
const ANSWER = 15_000;
const APPLY = 20_000;

const GOOD: Record<string, [number, number][]> = {
  '2g': [1, 6, 11].map((c) => [c, 20]),
  '5g': [
    [44, 40],
    [36, 40],
    [100, 80],
    [52, 80],
  ],
  '6g': [
    [5, 80],
    [37, 80],
    [69, 80],
  ],
};

type Air = Pick<WifiPlanRadio, 'band' | 'channel' | 'width'>;

function overlap(a: Air, b: Air): boolean {
  if (a.band !== b.band) return false;
  if (a.band === '2g') return Math.abs(a.channel - b.channel) < 5;
  const x = channelsOf(a.band as '5g' | '6g', a.channel, a.width);
  return channelsOf(b.band as '5g' | '6g', b.channel, b.width).some((c) => x.includes(c));
}

/** What the access points have applied by now. */
function catchUp(s: MockWifiPlan, main: MockRadio[], peers: { id: string }[], t: number) {
  s.aps ??= {};
  for (const p of peers) {
    s.aps[p.id] ??= main.map((r) => ({
      radio: r.name,
      band: r.band,
      channel: r.channel,
      width: r.width,
      power: r.band === '2g' ? 20 : 23,
    }));
    const o = s.orders?.[p.id];
    if (!o || t - o.at < APPLY) continue;
    for (const w of o.radios) Object.assign(s.aps[p.id]!.find((r) => r.radio === w.radio) ?? {}, w);
  }
}

function suggest(routers: WifiPlanRouter[]) {
  for (const band of ['2g', '5g', '6g']) {
    const all = routers.flatMap((router) =>
      router.radios.filter((r) => r.band === band).map((r) => ({ router, r })),
    );
    const others = (x: (typeof all)[number]) =>
      all.filter((o) => o.router !== x.router && overlap(o.r, x.r)).map((o) => o.router.name);
    const crossed = all.map(others);
    all.forEach((x, i) => {
      if (crossed[i]!.length) x.r.with = [...new Set(crossed[i])];
    });
    if (crossed.some((c) => c.length)) {
      const placed: Air[] = [];
      for (const { r } of all) {
        const free = GOOD[band]!.filter(
          ([channel, width]) => width <= r.width && !placed.some((p) => overlap(p, { ...r, channel, width })),
        );
        const [channel, width] = free.find(([c, w]) => c === r.channel && w === r.width) ??
          free.find(([c]) => c === r.channel) ??
          free[0] ?? [r.channel, r.width];
        placed.push({ band: r.band, channel, width });
        if (channel === r.channel && width === r.width) continue;
        r.to = { channel, width };
        if (band === '5g' && channelsOf('5g', channel, width).some((c) => isDfs('5g', c))) r.dfs = true;
      }
    }
    // The first access point is in the next room: too loud on 2.4 GHz.
    const near = band === '2g' ? all.find((x) => x.router.id)?.r : undefined;
    if (near && (near.power ?? 0) > 14) near.to = { ...near.to, power: 14 };
  }
}

export function plan(
  s: MockWifiPlan,
  main: { name: string; radios: (MockRadio & { power?: number })[] },
  peers: { id: string; name: string }[],
  t: number,
): WifiPlan {
  if (s.asked === undefined || t - s.asked >= TTL) return { waiting: false, routers: [] };
  catchUp(s, main.radios, peers, t);
  const waiting = peers.length > 0 && t - s.asked < ANSWER;
  const routers: WifiPlanRouter[] = [
    {
      name: main.name,
      state: 'ok',
      radios: main.radios
        .filter((r) => r.up)
        .map((r) => ({
          radio: r.name,
          band: r.band,
          channel: r.channel,
          width: r.width,
          ...(r.power ? { power: r.power } : {}),
        })),
    },
    ...peers.map((p): WifiPlanRouter => {
      const o = s.orders?.[p.id];
      return {
        id: p.id,
        name: p.name,
        state: waiting ? 'waiting' : 'ok',
        radios: waiting ? [] : s.aps![p.id]!.map((r) => ({ ...r })),
        ...(o ? { order: t - o.at < APPLY ? 'sent' : 'ok' } : {}),
      };
    }),
  ];
  if (!waiting) suggest(routers);
  return { looked: Math.floor(s.asked / 1000), waiting, routers };
}

export function look(s: MockWifiPlan, t: number) {
  s.asked = t;
  for (const [id, o] of Object.entries(s.orders ?? {})) if (t - o.at >= APPLY) delete s.orders![id];
}
