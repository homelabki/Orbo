// wi-fi sync (#354): `orbo.wifisync` in the demo, following router/ucode/orbo-wifisync.uc and
// router/lib/orbo/wifisync.uc (the source of truth, unit-tested there). There is no second router: an
// access point added here reports in a minute later, up to date; one that joins is synced after 3 s.
import type { ApUpdateItem, ApUpdates, WifiSyncLink, WifiSyncPeer, WifiSyncStatus } from '../api/types';
import { isClient } from './mesh';
import type { Configs } from './uci';

export interface MockWifiSync {
  peers?: { id: string; name: string; added: number }[];
  link?: { address: string; main?: string; at: number; updates?: boolean };
  /** access point updates (#394): started at, unix seconds. */
  updates?: { at: number; to: string; ids: string[]; stop?: number };
}

export type Reply<T> =
  | { ok: true; data: T }
  | { ok: false; kind: 'invalid' | 'not-found' | 'conflict'; fields: Record<string, string> };

const PREFIX = 'ORBOW1-';
const FIRST_NEWS = 60;
const SYNC = 3;
const ENC = ['sae-mixed', 'sae', 'psk2', 'none'];

const b64url = (s: string) =>
  btoa(String.fromCharCode(...new TextEncoder().encode(s)))
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/, '');

interface Code {
  v: 1;
  i: string;
  k: string;
  a: string;
  p?: number;
  q?: number;
  h?: string;
}

export const encodeCode = (c: Code) => PREFIX + b64url(JSON.stringify(c));

export function decodeCode(code: string): Code | null {
  const c = code.trim();
  if (!c.startsWith(PREFIX) || c.length > 512) return null;
  try {
    const raw = atob(c.slice(PREFIX.length).replace(/-/g, '+').replace(/_/g, '/'));
    const p = JSON.parse(new TextDecoder().decode(Uint8Array.from(raw, (ch) => ch.charCodeAt(0)))) as Code;
    const good =
      p.v === 1 &&
      /^[0-9a-f]{16}$/.test(p.i) &&
      /^[0-9a-f]{64}$/.test(p.k) &&
      /^\d+(\.\d+){3}$/.test(p.a) &&
      (p.p || p.q);
    return good ? p : null;
  } catch {
    return null;
  }
}

const aps = (cfg: Configs) =>
  Object.values(cfg.wireless ?? {}).filter(
    (s) => s['.type'] === 'wifi-iface' && (s.mode ?? 'ap') === 'ap' && typeof s.network === 'string',
  );

export function status(s: MockWifiSync, cfg: Configs, t: number): Reply<WifiSyncStatus> {
  const now = Math.floor(t / 1000);
  if (isClient(cfg)) {
    if (!s.link) return { ok: true, data: { role: 'follower' } };
    const { at, updates: _, ...who } = s.link;
    const done = now - at >= SYNC;
    const link: WifiSyncLink = { ...who, state: done ? 'ok' : 'pending' };
    if (done) Object.assign(link, { synced: at + SYNC, checked: now });
    return { ok: true, data: { role: 'follower', link } };
  }
  const peers = (s.peers ?? []).map((p): WifiSyncPeer => {
    const heard = now - p.added >= FIRST_NEWS;
    return { ...p, state: heard ? 'ok' : 'never', ...(heard ? { seen: now - (now % 60) } : {}) };
  });
  const unsupported = ['lan', 'guest', 'iot'].filter((n) =>
    aps(cfg).some((a) => a.network === n && !ENC.includes(String(a.encryption ?? 'none'))),
  );
  return {
    ok: true,
    data: { role: 'main', peers, unsupported, ready: aps(cfg).some((a) => a.network === 'lan') },
  };
}

const bad = (fields: Record<string, string>, kind: 'invalid' | 'not-found' | 'conflict' = 'invalid') =>
  ({ ok: false, kind, fields }) as const;

const hex = (seed: number, n: number) => {
  let out = '';
  for (let x = seed; out.length < n; x = (x * 48271 + 11) % 2147483647)
    out += x.toString(16).padStart(8, '0');
  return out.slice(0, n);
};

export function addPeer(
  s: MockWifiSync,
  cfg: Configs,
  name: string,
  t: number,
): Reply<{ id: string; code: string; status: WifiSyncStatus }> {
  const n = name.trim();
  if (isClient(cfg)) return bad({ role: 'not-allowed' });
  if (!n) return bad({ name: 'required' });
  if (n.length > 64) return bad({ name: 'bad-value' });
  if (s.peers?.some((p) => p.name === n)) return bad({ name: 'exists' });
  if (!aps(cfg).some((a) => a.network === 'lan')) return bad({ wifi: 'not-found' });
  const seed = (Math.floor(t) % 1_000_003) + (s.peers?.length ?? 0) * 7919 + 1;
  const id = hex(seed, 16);
  (s.peers ??= []).push({ id, name: n, added: Math.floor(t / 1000) });
  const host = Object.values(cfg.system ?? {}).find((x) => x['.type'] === 'system')?.hostname;
  const code = encodeCode({
    v: 1,
    i: id,
    k: hex(seed + 1, 64),
    a: String(cfg.network?.lan?.ipaddr ?? '192.168.1.1').split('/')[0]!,
    p: 8888,
    q: 8889,
    h: String(host ?? 'OpenWrt'),
  });
  const st = status(s, cfg, t);
  return st.ok ? { ok: true, data: { id, code, status: st.data } } : st;
}

export function removePeer(s: MockWifiSync, cfg: Configs, id: string, t: number): Reply<WifiSyncStatus> {
  if (!s.peers?.some((p) => p.id === id)) return bad({ id: 'not-found' }, 'not-found');
  s.peers = s.peers.filter((p) => p.id !== id);
  return status(s, cfg, t);
}

export function join(s: MockWifiSync, cfg: Configs, code: string, t: number): Reply<WifiSyncStatus> {
  if (!isClient(cfg)) return bad({ role: 'not-allowed' });
  if (!code.trim()) return bad({ code: 'required' });
  const c = decodeCode(code);
  if (!c) return bad({ code: 'bad-value' });
  s.link = { address: c.a, ...(c.h ? { main: c.h } : {}), at: Math.floor(t / 1000) };
  return status(s, cfg, t);
}

export function leave(s: MockWifiSync, cfg: Configs, t: number): Reply<WifiSyncStatus> {
  delete s.link;
  return status(s, cfg, t);
}

export function syncNow(s: MockWifiSync, cfg: Configs, t: number): Reply<WifiSyncStatus> {
  if (!isClient(cfg) || !s.link) return bad({}, 'not-found');
  s.link.at = Math.floor(t / 1000);
  return status(s, cfg, t);
}

/* ── access point updates (#394) ─────────────────────────────────────── */

/** What each one takes: to come and ask, then to install. */
const TAKE = 20;
const INSTALL = 40;

/** The release before `v`: what an access point of the demo runs until it is updated. */
export function previousOrbo(v: string): string {
  const [major = 1, minor = 0, patch = 0] = v.split(/[.-]/).map(Number);
  if (patch) return `${major}.${minor}.${patch - 1}-r1`;
  return minor ? `${major}.${minor - 1}.0-r1` : `${Math.max(0, major - 1)}.9.0-r1`;
}

function items(s: MockWifiSync, now: number): ApUpdateItem[] {
  const u = s.updates;
  if (!u) return [];
  return u.ids.map((id, i): ApUpdateItem => {
    const name = s.peers?.find((p) => p.id === id)?.name ?? '';
    const from = u.at + i * (TAKE + INSTALL);
    if (u.stop != null && from + TAKE > u.stop) return { id, name, state: 'skipped' };
    if (now >= from + TAKE + INSTALL) return { id, name, state: 'done', version: u.to };
    return { id, name, state: now >= from + TAKE ? 'running' : 'waiting' };
  });
}

/** In the demo the first access point lets this router update it, the second does not, the third is too old. */
export function updates(s: MockWifiSync, cfg: Configs, own: string, t: number): Reply<ApUpdates> {
  const now = Math.floor(t / 1000);
  if (isClient(cfg)) {
    const l = s.link;
    return {
      ok: true,
      data: {
        role: 'follower',
        version: own,
        ...(l ? { link: { main: l.main ?? l.address, allowed: l.updates === true } } : {}),
      },
    };
  }
  const list = items(s, now);
  const data: ApUpdates = {
    role: 'main',
    version: own,
    peers: (s.peers ?? []).map((p, i) => {
      if (now - p.added < FIRST_NEWS) return { id: p.id, name: p.name, updates: 'unknown', away: true };
      if (i % 3 === 2) return { id: p.id, name: p.name, updates: 'old', away: false };
      const version = list.find((x) => x.id === p.id)?.version ?? previousOrbo(own);
      const behind = version !== own;
      return { id: p.id, name: p.name, updates: i % 3 ? 'off' : 'on', away: false, version, behind };
    }),
  };
  if (s.updates) {
    const busy = list.some((x) => x.state === 'waiting' || x.state === 'running');
    const stop = s.updates.stop != null;
    data.queue = {
      at: s.updates.at,
      state: busy
        ? stop
          ? 'stopping'
          : 'running'
        : list.some((x) => x.state === 'skipped')
          ? 'cancelled'
          : 'done',
      items: list,
    };
  }
  return { ok: true, data };
}

export function updatesStart(
  s: MockWifiSync,
  cfg: Configs,
  own: string,
  ids: string[],
  t: number,
): Reply<ApUpdates> {
  const v = updates(s, cfg, own, t);
  if (!v.ok) return v;
  if (v.data.role !== 'main') return bad({ role: 'not-allowed' });
  if (!ids.length) return bad({ ids: 'required' });
  for (const id of ids) {
    const p = v.data.peers?.find((x) => x.id === id);
    if (!p) return bad({ ids: 'not-found' });
    if (p.updates !== 'on') return bad({ ids: p.updates });
  }
  if (v.data.queue && ['running', 'stopping'].includes(v.data.queue.state)) return bad({}, 'conflict');
  s.updates = { at: Math.floor(t / 1000), to: own, ids: [...ids] };
  return updates(s, cfg, own, t);
}

export function updatesStop(s: MockWifiSync, cfg: Configs, own: string, t: number): Reply<ApUpdates> {
  const v = updates(s, cfg, own, t);
  if (!v.ok) return v;
  if (!s.updates || v.data.queue?.state !== 'running') return bad({}, 'not-found');
  s.updates.stop = Math.floor(t / 1000);
  return updates(s, cfg, own, t);
}

export function updatesAllow(
  s: MockWifiSync,
  cfg: Configs,
  own: string,
  enabled: boolean,
  t: number,
): Reply<ApUpdates> {
  if (!isClient(cfg) || !s.link) return bad({}, 'not-found');
  s.link.updates = enabled;
  return updates(s, cfg, own, t);
}
