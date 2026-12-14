// Guided connection check (#357) in the demo, like router/lib/orbo/check.uc: a step every half second on the
// uplink in use, everything answering (the demo's cables can be unplugged by removing or changing uplinks).
// Tools answer with sample output after a moment.
import type { CheckStatus, CheckStep, CheckTool, CheckVerdict, WanOverview } from '../api/types';

export interface MockCheck {
  /** ms. */
  started?: number;
  tool?: { kind: CheckTool; host: string; started: number };
}

const STEP_MS = 500;
const TOOL_MS = 1500;
const IP4 = /^\d{1,3}(\.\d{1,3}){3}$/;
const NAME =
  /^[A-Za-z0-9_]([A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?(\.[A-Za-z0-9_]([A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?)*\.?$/;

export function validHost(h: string): boolean {
  if (h.includes(':')) return /^[0-9A-Fa-f:.]{2,45}$/.test(h) && !h.includes(':::');
  if (/^[0-9.]+$/.test(h)) return IP4.test(h) && h.split('.').every((n) => +n < 256);
  return h.length <= 253 && NAME.test(h);
}

function output(kind: CheckTool, host: string): string {
  if (kind === 'dns')
    return `Server:\t\t127.0.0.1\nAddress:\t127.0.0.1:53\n\nName:\t${host}\nAddress: 203.0.113.80\n`;
  if (kind === 'trace')
    return `traceroute to ${host} (203.0.113.80), 20 hops max, 46 byte packets\n 1  203.0.113.1  1.204 ms\n 2  198.51.100.9  4.871 ms\n 3  203.0.113.80  8.315 ms\n`;
  const lines = [0, 1, 2, 3, 4].map((i) => `64 bytes from 203.0.113.80: seq=${i} ttl=57 time=8.${i + 1} ms`);
  return `PING ${host} (203.0.113.80): 56 data bytes\n${lines.join('\n')}\n\n5 packets transmitted, 5 packets received, 0% packet loss\n`;
}

export function status(s: MockCheck, ov: WanOverview, t: number): CheckStatus {
  const out: CheckStatus = { running: false, steps: [] };
  if (s.started !== undefined) {
    const lines = ov.uplinks.filter((u) => u.mwan3 !== 'disabled');
    const u =
      lines.find((x) => x.up && x.mwan3 !== 'offline' && x.mwan3 !== 'standby') ??
      lines.find((x) => x.up) ??
      lines[0];
    const down = lines.filter((x) => x !== u && x.mwan3 && !x.up).map((x) => x.name ?? x.interface);
    const all: CheckStep[] = !u
      ? []
      : !u.up
        ? [{ id: 'link', status: 'fail' }]
        : [
            { id: 'link', status: 'ok' },
            { id: 'address', status: 'ok', address: u.ipv4?.address },
            { id: 'gateway', status: 'ok', address: u.ipv4?.gateway, ms: 1.2 },
            { id: 'internet', status: 'ok', address: '1.1.1.1', ms: 8.2 },
            { id: 'dns', status: 'ok' },
            { id: 'web', status: 'ok' },
          ];
    const done = Math.floor((t - s.started) / STEP_MS);
    out.started = Math.floor(s.started / 1000);
    out.running = done <= all.length;
    out.steps = all.slice(0, done);
    out.host = 'cp.cloudflare.com';
    if (u)
      out.line = {
        interface: u.interface,
        up: u.up,
        proto: u.proto,
        ...(u.name ? { name: u.name } : {}),
        ...(u.ipv4 ? { address: u.ipv4.address, gateway: u.ipv4.gateway } : {}),
      };
    if (!out.running) {
      const verdict: CheckVerdict = !u
        ? 'none'
        : !u.up
          ? u.interface === 'wwan'
            ? 'wifi'
            : 'cable'
          : down.length
            ? 'backup'
            : 'ok';
      Object.assign(out, { verdict, finished: Math.floor((s.started + all.length * STEP_MS) / 1000) });
      if (down.length) out.down = down;
    }
  }
  if (s.tool) {
    const running = t - s.tool.started < TOOL_MS;
    out.tool = {
      ...s.tool,
      started: Math.floor(s.tool.started / 1000),
      running,
      output: running ? '' : output(s.tool.kind, s.tool.host),
    };
  }
  return out;
}
