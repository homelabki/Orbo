// Connection quality for the demo (#254), like `orbo.wan quality`: 24 hours of minute samples per
// uplink, a pure function of the clock (the same numbers on every poll and every run).
//
// The story matches the Logs board: Fiber went offline 290 minutes before the demo started and came
// back 4 minutes later (dual WAN moved the traffic to Cable meanwhile), with loss building up just
// before. Fiber is fast and steady (8 ms, a little slower in the evening); Cable is slower and
// jitterier, busier in the evening. One Internet unless dual WAN (#217): outside dual WAN only the
// uplink in use is listed, like the router measures it.
import type {
  ConnectionQuality,
  QualityLive,
  QualityLivePoint,
  QualitySample,
  QualityState,
  UplinkId,
  UplinkQuality,
  WanOverview,
} from '$api';
import { isDual, shownUplinks } from '$lib/uplinks';
import { noise } from './clock';
import { UPLINKS, WWAN_UPLINK } from './fixtures/router';

const SEED = 254;
const DAY = 1440;
/** The Fiber outage of the Logs board (events.ts): minutes before the demo started. */
const OUTAGE = { from: 290, to: 286 };

interface Line {
  base: number;
  jitter: number;
  evening: number;
  loss: number;
  gw: number;
}

const LINES: Record<UplinkId, Line> = {
  wan: { base: UPLINKS.wan.latency, jitter: 0.8, evening: 4, loss: 0.004, gw: 0.6 },
  wan2: { base: UPLINKS.wan2.latency, jitter: 2.6, evening: 11, loss: 0.02, gw: 1.8 },
  wwan: { base: WWAN_UPLINK.latency, jitter: 6, evening: 8, loss: 0.03, gw: 3.5 },
};

const round1 = (v: number) => Math.round(v * 10) / 10;

/** Busy hours in Paris time (the demo's): 0 at night, 1 around 21:00. */
function evening(t: number): number {
  const h = (((t / 3600 + 1) % 24) + 24) % 24;
  return Math.max(0, 1 - Math.abs(h - 21) / 3.5);
}

function sample(id: UplinkId, t: number, state: QualityState, failing: number): QualitySample {
  const l = LINES[id];
  const m = Math.floor(t / 60);
  const n = (k: string) => noise(`${id}:${k}`, SEED, m);
  if (failing >= 1) return { t, state, loss: 100 };
  const busy = evening(t);
  const spike = n('spike') < 0.01 ? 6 + n('spikeMs') * 20 : 0;
  const ms = l.base + busy * l.evening + n('ms') * l.jitter * 1.5 + spike;
  const jitter = l.jitter * (0.5 + n('j') + busy * 0.8) + spike / 4;
  // Mostly no loss; now and then a lost ping or two (10 per minute), more when busy or failing.
  const lost =
    failing > 0 ? failing * 100 : n('loss') < l.loss * (1 + busy * 2) ? (1 + Math.floor(n('n') * 2)) * 10 : 0;
  return {
    t,
    state,
    ms: round1(ms),
    jitter: round1(jitter),
    loss: lost,
    gw: round1(l.gw + n('gw') * l.gw * 0.4),
    gw_loss: 0,
  };
}

/**
 * `ConnectionQuality` at `nowMs`, for a demo that started at `startMs`, with the uplinks of `ov`
 * (the current overview).
 */
export function quality(ov: WanOverview, startMs: number, nowMs: number): ConnectionQuality {
  const now = Math.floor(nowMs / 60_000) * 60;
  const start = Math.floor(startMs / 60_000) * 60;
  const dual = isDual(ov);
  const shown = dual ? ov.uplinks.filter((u) => u.mwan3 !== 'disabled') : shownUplinks(ov);
  const out: UplinkQuality[] = [];
  for (const u of shown) {
    const id = u.interface;
    const samples: QualitySample[] = [];
    for (let i = DAY - 1; i >= 0; i--) {
      const t = now - i * 60;
      const ago = (start - t) / 60;
      const outage = dual && ago <= OUTAGE.from && ago > OUTAGE.to;
      // Fiber failing: 20 %, then 60 % lost in the two minutes before mwan3 gave up on it.
      const failing =
        id === 'wan' && dual
          ? outage
            ? 1
            : ago === OUTAGE.from + 1
              ? 0.6
              : ago === OUTAGE.from + 2
                ? 0.2
                : 0
          : 0;
      // An uplink down right now (unplugged in the demo) is down for the last hour.
      if (!u.up && t >= now - 3600) {
        samples.push({ t, state: 'down' });
        continue;
      }
      let state: QualityState = 'up';
      if (id === 'wan' && outage) state = 'down';
      else if (u.mwan3 === 'standby') state = outage ? 'up' : 'standby';
      samples.push(sample(id, t, state, failing));
    }
    out.push({
      interface: id,
      targets: ['1.1.1.1', '9.9.9.9'],
      ...(u.ipv4?.gateway ? { gateway: u.ipv4.gateway } : {}),
      samples,
    });
  }
  return { enabled: true, interval: 60, count: 5, uplinks: out, ...(out.length ? { updated: now } : {}) };
}

// live view (#308): like `orbo.wan qualityLive`, one ping per target (two targets) per round, a round
// every 2 s, a pure function of the clock. Same uplinks and roles as `quality`; a down uplink is
// listed without pings.
export function live(ov: WanOverview, nowMs: number): QualityLive {
  const t = Math.floor(nowMs / 2000) * 2;
  const dual = isDual(ov);
  const shown = dual ? ov.uplinks.filter((u) => u.mwan3 !== 'disabled') : shownUplinks(ov);
  const targets = ['1.1.1.1', '9.9.9.9'];
  const uplinks = shown.map((u): QualityLivePoint => {
    const id = u.interface;
    const state: QualityState = !u.up ? 'down' : u.mwan3 === 'standby' ? 'standby' : 'up';
    if (!u.up) return { interface: id, state, targets: [] };
    const l = LINES[id];
    const n = (k: string) => noise(`${id}:live:${k}`, SEED, t);
    // Now and then one of the two pings is lost.
    const lost = n('loss') < l.loss * 4 ? 1 : 0;
    const spike = n('spike') < 0.03 ? 5 + n('spikeMs') * 15 : 0;
    const ms = l.base + evening(t) * l.evening + (n('ms') - 0.5) * l.jitter * 3 + spike;
    return { interface: id, state, targets, ms: round1(Math.max(1, ms)), loss: lost * 50 };
  });
  return { enabled: true, interval: 2, t, uplinks };
}
