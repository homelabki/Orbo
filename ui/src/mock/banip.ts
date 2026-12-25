// banip (#364): banIP in the demo, mirroring router/ucode/orbo-banip.uc. Not installed at first; once
// installed it is off, and turning it on takes LOAD_MS (loading) before the lists are in force.
import type { ApiError } from '../api/errors';
import type { BanipAllow, BanipStatus } from '../api/types';

export const LOAD_MS = 4000;

export interface MockBanip {
  enabled: boolean;
  lists: string[];
  allow: BanipAllow[];
  /** When banIP last (re)started, ms. */
  startedAt: number;
}

export type Issue = Pick<ApiError, 'kind' | 'message'> & { fields?: Record<string, string> };

/** Orbo's lists: [feed, entries in the demo, packets dropped per hour in / out]. */
const LISTS: [string, number, number, number][] = [
  ['spamhaus', 1861, 46, 1],
  ['dshield', 20, 112, 0],
  ['debl', 26_271, 64, 0],
  ['cinsscore', 15_000, 158, 0],
  ['hagezi', 37_423, 0, 3],
];
const RECOMMENDED = ['spamhaus', 'dshield'];
const AUTOMATIC = [
  '10.0.0.0/8',
  '100.64.0.0/10',
  '169.254.0.0/16',
  '172.16.0.0/12',
  '192.168.0.0/16',
  'fc00::/7',
  '203.0.113.27',
  '203.0.113.1',
  '1.1.1.1',
  '9.9.9.9',
];
const MEMORY = { total: 988, available: 612, base: 64 };

export const fresh = (): MockBanip => ({ enabled: false, lists: [], allow: [], startedAt: 0 });

export function status(st: MockBanip, installed: boolean, t: number): BanipStatus {
  if (!installed)
    return {
      installed: false,
      enabled: false,
      state: 'off',
      custom: false,
      lists: [],
      allow: [],
      automatic: [],
      blocked: 0,
    };
  const loadedAt = st.startedAt + LOAD_MS;
  const active = st.enabled && t >= loadedAt;
  const hours = active ? (t - loadedAt) / 3_600_000 : 0;
  const lists = LISTS.map(([id, entries, perIn, perOut]) => {
    const loaded = active && st.lists.includes(id);
    return {
      id,
      known: true,
      selected: st.lists.includes(id),
      recommended: RECOMMENDED.includes(id),
      loaded,
      memory: Math.ceil(entries / 1000),
      inbound: loaded ? Math.floor(perIn * hours) : 0,
      outbound: loaded ? Math.floor(perOut * hours) : 0,
    };
  });
  return {
    installed: true,
    enabled: st.enabled,
    state: !st.enabled ? 'off' : active ? 'active' : 'loading',
    custom: false,
    lists,
    allow: st.allow.map((a) => ({ ...a })),
    automatic: st.enabled ? AUTOMATIC : [],
    blocked: lists.reduce((n, l) => n + l.inbound + l.outbound, 0),
    memory: MEMORY,
    ...(active
      ? {
          entries: LISTS.reduce((n, [id, e]) => n + (st.lists.includes(id) ? e : 0), 0),
          loaded_at: Math.floor(loadedAt / 1000),
        }
      : {}),
  };
}

function listsIssue(lists: string[]): Issue | null {
  const code = !lists.length
    ? 'required'
    : lists.every((l) => LISTS.some(([id]) => id === l))
      ? null
      : 'not-found';
  return code && { kind: 'invalid', message: 'choose at least one known list', fields: { lists: code } };
}

export function setEnabled(st: MockBanip, enabled: boolean, lists: string[] | undefined, t: number) {
  if (enabled) {
    const next = lists ?? st.lists;
    const bad = listsIssue(next);
    if (bad) return bad;
    st.lists = [...next];
    st.startedAt = t;
  }
  st.enabled = enabled;
  return null;
}

export function setLists(st: MockBanip, lists: string[], t: number): Issue | null {
  const bad = listsIssue(lists);
  if (bad) return bad;
  st.lists = [...lists];
  st.startedAt = t;
  return null;
}

/** Simpler than the router's check, which also canonicalises the address. */
export function addAllow(st: MockBanip, address: string, name?: string): Issue | null {
  const a = address.trim().toLowerCase();
  const m = /^(?:(\d{1,3}(?:\.\d{1,3}){3})|[0-9a-f]*:[0-9a-f:]+)(?:\/(\d{1,3}))?$/.exec(a);
  const v4 = !!m?.[1];
  const bits = v4 ? 32 : 128;
  const code = !a
    ? 'required'
    : !m || Number(m[2] ?? 0) > bits || (v4 && m[1]!.split('.').some((x) => Number(x) > 255))
      ? 'bad-address'
      : m[2] !== undefined && Number(m[2]) < (v4 ? 8 : 16)
        ? 'too-wide'
        : st.allow.some((x) => x.address === a)
          ? 'exists'
          : null;
  if (code) return { kind: 'invalid', message: 'Bad allow list address', fields: { address: code } };
  st.allow.push({ address: a, kind: 'ip', ...(name?.trim() ? { name: name.trim() } : {}) });
  return null;
}

export function removeAllow(st: MockBanip, address: string): Issue | null {
  const i = st.allow.findIndex((x) => x.address === address);
  if (i < 0)
    return {
      kind: 'not-found',
      message: `${address} is not in the allow list`,
      fields: { address: 'not-found' },
    };
  st.allow.splice(i, 1);
  return null;
}

export function update(st: MockBanip, t: number): Issue | null {
  if (!st.enabled) return { kind: 'conflict', message: 'banIP is off' };
  st.startedAt = t;
  return null;
}
