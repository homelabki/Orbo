// guest access (#359): `orbo.guestpass` in the demo, following router/lib/orbo/guestpass.uc (the source of
// truth, unit-tested there). The demo's clock is always right; the end is applied when somebody looks.
import type { ChangeOp, GuestPassInput, GuestPassStatus, UciSection } from '../api/types';
import { isClient } from './mesh';
import { parisOffset } from './runtime';
import type { Configs } from './uci';
import { Ops } from './wizard';

export type Started = { ops: ChangeOp[]; label: string } | { fields: Record<string, string> };

/** `end` answered, the job not run yet: `ending` for that long, seconds. */
const ENDING = 3;
export interface MockGuestPass {
  /** `end` was asked for: unix seconds. */
  endAt?: number;
}

const ALPHABET = 'abcdefghjkmnpqrstuvwxyz23456789';

export function password(): string {
  let out = '';
  while (out.length < 14) {
    if (out.length % 5 === 4) out += '-';
    const c = crypto.getRandomValues(new Uint8Array(1))[0]!;
    if (c < 248) out += ALPHABET[c % 31];
  }
  return out;
}

const guestAps = (cfg: Configs) => {
  const all = Object.values(cfg.wireless ?? {}).filter(
    (s) => s['.type'] === 'wifi-iface' && (s.mode ?? 'ap') === 'ap' && s.network === 'guest',
  );
  const first = all.find((s) => s.disabled !== '1') ?? all[0];
  return all.filter((s) => s.ssid === first?.ssid);
};

const passOf = (cfg: Configs): UciSection | undefined =>
  cfg.orbo?.guest_pass?.id ? cfg.orbo.guest_pass : undefined;

/** Midnight after Sunday, in Paris. */
export function weekendEnd(now: number): number {
  const off = (t: number) => parisOffset(t * 1000);
  const day = Math.floor((now + off(now)) / 86400);
  const target = (day + ((7 - ((day + 4) % 7)) % 7) + 1) * 86400;
  return target - off(target - off(now));
}

export function status(s: MockGuestPass, cfg: Configs, now: number): GuestPassStatus {
  const aps = guestAps(cfg);
  const pass = passOf(cfg);
  const out: GuestPassStatus = { ready: aps.length > 0 && !isClient(cfg), clock: true };
  if (!out.ready) out.reason = aps.length ? 'follower' : 'no-guest';
  if (pass) {
    const left = Math.max(0, Number(pass.until) - now);
    const ending = s.endAt !== undefined || left === 0;
    out.pass = {
      state: ending ? 'ending' : 'active',
      ssid: String(aps[0]?.ssid ?? ''),
      section: aps[0]?.['.name'] ?? '',
      end: pass.end === 'off' ? 'off' : 'password',
      left: ending ? 0 : left,
    };
  }
  return out;
}

export function start(cfg: Configs, a: GuestPassInput, now: number): Started {
  const aps = guestAps(cfg);
  const fields: Record<string, string> = {};
  if (!aps.length) fields.guest = 'not-found';
  if (!a.weekend && !a.hours) fields.duration = 'required';
  else if (!a.weekend && !(Number.isInteger(a.hours) && a.hours! >= 1 && a.hours! <= 168))
    fields.duration = 'out-of-range';
  if (!['password', 'off'].includes(a.end)) fields.end = 'bad-value';
  if (Object.keys(fields).length) return { fields };
  const until = a.weekend ? weekendEnd(now) : now + a.hours! * 3600;
  const o = new Ops(cfg);
  const key = password();
  for (const s of aps)
    o.set('wireless', s['.name'], {
      key,
      disabled: '',
      ...((s.encryption ?? 'none') === 'none' ? { encryption: 'sae-mixed' } : {}),
    });
  o.ensure('orbo', 'guest_pass', 'guest_pass', {
    id: `${now}`,
    iface: aps.map((s) => s['.name']).join(' '),
    seconds: `${until - now}`,
    until: `${until}`,
    end: a.end,
    off: '',
  });
  return { ops: o.ops, label: a.weekend ? 'Guest access for the weekend' : `Guest access for ${a.hours} h` };
}

/** The job's change once the pass is over, or null. */
export function due(s: MockGuestPass, cfg: Configs, now: number): ChangeOp[] | null {
  const pass = passOf(cfg);
  if (!pass) {
    delete s.endAt;
    return null;
  }
  if (now < Number(pass.until) && !(s.endAt !== undefined && now >= s.endAt + ENDING)) return null;
  delete s.endAt;
  const o = new Ops(cfg);
  const key = password();
  for (const x of guestAps(cfg))
    o.set('wireless', x['.name'], { key, ...(pass.end === 'off' ? { disabled: '1' } : {}) });
  o.set('orbo', 'guest_pass', {
    id: '',
    iface: '',
    seconds: '',
    until: '',
    end: '',
    off: pass.end === 'off' ? '1' : '',
  });
  return o.ops;
}
