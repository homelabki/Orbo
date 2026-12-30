// dns (#56): `orbo.dns` in the mock, as pure functions of the config. Mirrors router/lib/orbo/dns.uc
// (the source of truth): status read from `dhcp`, `orbo` and `https-dns-proxy`, and every write turned
// into change ops for safe apply. Counters and lookups are simulated from the clock and the demo
// clients, so they grow while the demo runs and agree with the DNS board.
import type {
  Blocklist,
  BlocklistSet,
  ChangeOp,
  DnsFilteringSet,
  DnsInsights,
  DnsLog,
  DnsLogEntry,
  DnsRange,
  DnsSchedule,
  DnsStatus,
  DnsUpstreamSet,
  DohProvider,
  DohProviderId,
  UciSection,
  UciValue,
} from '../api/types';
import { hash } from './clock';
import { CLIENTS } from './fixtures';
import type { Configs } from './uci';

export const DNS_LABEL = 'DNS';
export const QUERY_LOG = '/tmp/orbo-dns-query.log';
const SERVERS_NAME = '.orbo-blocklist.servers';
const DOH_PORTS = [5053, 5054];
const DOH_SECTIONS = ['orbo_doh1', 'orbo_doh2'];
const DOH_MAIN = { dnsmasq_config_update: '-', force_dns: '0', heartbeat_domain: '-' };
const SCHEDULES: DnsSchedule[] = ['daily', 'weekly', 'manual'];
const MAX_LISTS = 16;
const MAX_ALLOW = 500;
const MAX_SERVERS = 4;

export const PROVIDERS: Record<
  Exclude<DohProviderId, 'custom'>,
  { name: string; url: string; bootstrap: string[] }
> = {
  quad9: { name: 'Quad9', url: 'https://dns.quad9.net/dns-query', bootstrap: ['9.9.9.9', '149.112.112.112'] },
  cloudflare: {
    name: 'Cloudflare',
    url: 'https://cloudflare-dns.com/dns-query',
    bootstrap: ['1.1.1.1', '1.0.0.1'],
  },
  google: { name: 'Google', url: 'https://dns.google/dns-query', bootstrap: ['8.8.8.8', '8.8.4.4'] },
};
const DEFAULT_DOH: (keyof typeof PROVIDERS)[] = ['quad9', 'cloudflare'];

/** Domains of the board's lists; other URLs get a stable made-up size. */
const LIST_SIZES: Record<string, number> = {
  'https://small.oisd.nl/domainswild': 182431,
  'https://raw.githubusercontent.com/Perflyst/PiHoleBlocklist/master/SmartTV.txt': 3208,
};

const DOMAIN = /^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?)+$/;
const URL_RE = /^https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?(\/[A-Za-z0-9._~!$&()*+,;=:@%/?-]*)?$/;
const HHMM = /^([01][0-9]|2[0-3]):([0-5][0-9])$/;
const TAG = /^[A-Za-z0-9_]{1,32}$/;
const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;

type Values = Record<string, UciValue>;
type Built = { ok: true; ops: ChangeOp[] } | { ok: false; fields: Record<string, string> };

const str = (v: unknown): string | undefined => (typeof v === 'string' ? v : undefined);
const list = (v: unknown): string[] =>
  Array.isArray(v) ? (v as string[]) : typeof v === 'string' ? v.split(/\s+/).filter(Boolean) : [];
const sections = (cfg: Configs, config: string, type?: string): UciSection[] =>
  Object.values(cfg[config] ?? {})
    .filter((s) => !type || s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

export function domainOf(s: unknown): string | null {
  if (typeof s !== 'string') return null;
  let d = s.trim().toLowerCase();
  if (d.endsWith('.')) d = d.slice(0, -1);
  if (!d || d.length > 253 || !DOMAIN.test(d) || /^[0-9.]+$/.test(d)) return null;
  return d;
}
export const isUrl = (s: unknown): s is string => typeof s === 'string' && s.length <= 512 && URL_RE.test(s);

const mainDnsmasq = (cfg: Configs) => sections(cfg, 'dhcp', 'dnsmasq')[0];
const serversPath = (s: UciSection) =>
  `${(str(s.confdir) ?? `/tmp/dnsmasq.${s['.name']}.d`).split(',')[0]}/${SERVERS_NAME}`;
const filteringActive = (s?: UciSection) => !!s && str(s.serversfile) === serversPath(s);
const queryLogActive = (s?: UciSection) => !!s && s.logqueries === '1' && s.logfacility === QUERY_LOG;

/** Builds ops against `cfg`, leaving out values that are already set (as orbo.uciops does). */
class Ops {
  readonly ops: ChangeOp[] = [];
  private readonly added = new Set<string>();
  private readonly removed = new Set<string>();
  constructor(private readonly cfg: Configs) {}
  has(config: string, name: string) {
    const k = `${config}.${name}`;
    return !this.removed.has(k) && (this.added.has(k) || !!this.cfg[config]?.[name]);
  }
  set(config: string, section: string, values: Values) {
    const s = this.cfg[config]?.[section];
    const changed: Values = {};
    for (const [k, v] of Object.entries(values)) {
      const cur = s?.[k];
      const same = Array.isArray(v)
        ? Array.isArray(cur)
          ? cur.join('\0') === v.join('\0')
          : v.length === 0 && cur === undefined
        : v === ''
          ? cur === undefined
          : cur === v;
      if (!same) changed[k] = v;
    }
    if (Object.keys(changed).length) this.ops.push({ op: 'set', config, section, values: changed });
  }
  ensure(config: string, type: string, name: string, values: Values) {
    if (this.has(config, name)) return this.set(config, name, values);
    const v = Object.fromEntries(
      Object.entries(values).filter(([, x]) => x !== '' && !(Array.isArray(x) && !x.length)),
    );
    this.ops.push({ op: 'add', config, type, name, values: v });
    this.added.add(`${config}.${name}`);
  }
  remove(config: string, name: string) {
    if (!this.has(config, name)) return;
    this.ops.push({ op: 'delete', config, section: name });
    this.removed.add(`${config}.${name}`);
  }
}

/* ── reading ─────────────────────────────────────────────────────────── */

function settingsOf(s?: UciSection) {
  const at = str(s?.update_at);
  return {
    filtering: s?.filtering === '1',
    schedule: SCHEDULES.includes(s?.schedule as DnsSchedule) ? (s!.schedule as DnsSchedule) : 'daily',
    update_at: at && HHMM.test(at) ? at : '04:12',
    max_domains: Number(str(s?.max_domains) ?? 300000) || 300000,
    allow: list(s?.allow).filter((a) => domainOf(a)),
  };
}

export function listsOf(cfg: Configs) {
  return sections(cfg, 'orbo', 'dns_list').map((s) => ({
    id: s['.name'],
    name: str(s.name) ?? s['.name'],
    url: str(s.url) ?? '',
    enabled: s.enabled !== '0',
  }));
}

export function groupsOf(cfg: Configs) {
  const ids = new Set(listsOf(cfg).map((l) => l.id));
  return sections(cfg, 'orbo', 'dns_group')
    .filter((s) => TAG.test(str(s.tag) ?? ''))
    .map((s) => ({ tag: str(s.tag)!, lists: list(s.list).filter((id) => ids.has(id)) }));
}

function dohOf(cfg: Configs): DohProvider[] {
  return sections(cfg, 'https-dns-proxy', 'https-dns-proxy')
    .filter((s) => str(s.resolver_url))
    .map((s) => {
      const url = str(s.resolver_url)!;
      const id = (Object.keys(PROVIDERS) as (keyof typeof PROVIDERS)[]).find((k) => PROVIDERS[k].url === url);
      return {
        id: (id ?? 'custom') as DohProviderId,
        name: id ? PROVIDERS[id].name : url.replace(/^https?:\/\/([^/:]+).*$/, '$1'),
        url,
        bootstrap: list(s.bootstrap_dns)
          .flatMap((b) => b.split(','))
          .filter(Boolean),
        port: Number(str(s.listen_port) ?? 5053),
      };
    })
    .sort((a, b) => a.port - b.port);
}

const listSize = (url: string) => LIST_SIZES[url] ?? 1000 + (hash(url) % 40000);

/** Last scheduled update before `t` (seconds), in the router's (= browser's) local time. */
function lastSlot(schedule: DnsSchedule, at: string, t: number): number | null {
  if (schedule === 'manual') return null;
  const [h, m] = at.split(':').map(Number);
  const d = new Date(t * 1000);
  d.setHours(h!, m!, 0, 0);
  if (d.getTime() > t * 1000) d.setDate(d.getDate() - 1);
  if (schedule === 'weekly') while (d.getDay() !== 1) d.setDate(d.getDate() - 1);
  return Math.floor(d.getTime() / 1000);
}

function nextSlot(schedule: DnsSchedule, at: string, t: number): number | null {
  const last = lastSlot(schedule, at, t);
  if (last === null) return null;
  const d = new Date(last * 1000);
  d.setDate(d.getDate() + (schedule === 'weekly' ? 7 : 1));
  return Math.floor(d.getTime() / 1000);
}

const midnight = (t: number) => {
  const d = new Date(t * 1000);
  d.setHours(0, 0, 0, 0);
  return Math.floor(d.getTime() / 1000);
};
const dayOf = (t: number) => {
  const d = new Date(t * 1000);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

export interface DnsMockCtx {
  /** Running config (what dnsmasq uses) and the session's view (committed + staged). */
  running: Configs;
  view: Configs;
  /** Unix seconds. */
  now: number;
  /** Demo start, Unix seconds. */
  start: number;
  /** Last "Update now" (Unix seconds). */
  updatedAt?: number;
  queued?: boolean;
  /** https-dns-proxy is installed (#403). */
  doh?: boolean;
}

/** Lookups today: ~41 900 by 14:00 on the board, about 0.83 per second. */
function queriesSince(from: number, to: number) {
  return Math.max(0, Math.floor((to - from) * 0.83));
}

export function dnsStatus(c: DnsMockCtx): DnsStatus {
  const sec = mainDnsmasq(c.view);
  const set = settingsOf(c.view.orbo?.dns);
  const run = settingsOf(c.running.orbo?.dns);
  const groups = groupsOf(c.view);
  const inGroup = new Set(groups.flatMap((g) => g.lists));
  const slot = lastSlot(set.schedule, set.update_at, c.now) ?? c.start;
  const updated = Math.max(c.updatedAt ?? 0, Math.min(slot, c.now));
  const lists: Blocklist[] = listsOf(c.view).map((l) => {
    const used = (set.filtering && l.enabled) || inGroup.has(l.id);
    return {
      ...l,
      domains: used ? listSize(l.url) : 0,
      status: used ? 'ok' : 'off',
      ...(used ? { updated_at: updated, checked_at: updated } : {}),
    };
  });
  const runLists = listsOf(c.running).filter((l) => run.filtering && l.enabled);
  const domains = filteringActive(mainDnsmasq(c.running))
    ? Math.min(
        run.max_domains,
        runLists.reduce((n, l) => n + listSize(l.url), 0),
      ) - run.allow.length
    : 0;
  const day0 = midnight(c.now);
  const queries = queriesSince(day0, c.now);
  const logOn = queryLogActive(mainDnsmasq(c.running));
  const next = nextSlot(set.schedule, set.update_at, c.now);
  return {
    filtering: set.filtering,
    schedule: set.schedule,
    update_at: set.update_at,
    lists,
    allow: set.allow,
    groups: groups.map((g) => ({
      ...g,
      domains: g.lists.reduce((n, id) => n + listSize(lists.find((l) => l.id === id)?.url ?? ''), 0),
    })),
    domains: Math.max(0, domains),
    capped: false,
    max_domains: set.max_domains,
    query_log: queryLogActive(sec),
    rebind_protection: sec?.rebind_protection !== '0',
    upstream: {
      ...upstreamOf(sec, c.view),
      doh_available: c.doh ?? true,
      ...(c.running.orbo?.dns?.doh_pending ? { doh_pending: true as const } : {}), // #403
      doh_running: dohOf(c.running).length > 0,
    },
    stats: {
      day: dayOf(c.now),
      queries,
      blocked: logOn && domains > 0 ? Math.floor(queries * 0.029) : null,
      ...(logOn ? { blocked_since: day0 } : {}),
      since: day0,
      source: 'dnsmasq',
    },
    updating: false,
    queued: !!c.queued,
    ...(lists.some((l) => l.updated_at) ? { last_update: updated } : {}),
    ...(next !== null ? { next_update: next } : {}),
    cron: true,
  };
}

function upstreamOf(sec: UciSection | undefined, cfg: Configs) {
  const servers = list(sec?.server).filter((s) => !s.includes('/'));
  const doh = dohOf(cfg);
  const isDoh = (s: string) => DOH_PORTS.some((p) => s === `127.0.0.1#${p}`);
  if (sec?.noresolv !== '1') return { mode: 'provider' as const, servers: [], doh };
  if (servers.length && servers.every(isDoh)) return { mode: 'encrypted' as const, servers: [], doh };
  return { mode: 'custom' as const, servers, doh };
}

/** Board "Recent lookups" and "Top blocked domains", sliding with the clock (one lookup per 5 s). */
const LOOKUPS: [domain: string, blocked: boolean][] = [
  ['telemetry.smarttv-metrics.com', true],
  ['mail.office-suite.example', false],
  ['ads.tracker-cdn.net', true],
  ['connectivity-check.example.net', false],
  ['pool.ntp.org', false],
  ['api.climate-cloud.example', false],
  ['pixel.adsync-network.io', true],
  ['www.wikipedia.org', false],
  ['metrics.appstats-collector.net', true],
  ['cdn.shop-checkout.net', false],
  ['beacon.clickmeter-cdn.com', true],
  ['updates.example-os.com', false],
];
const TOP = [
  ['ads.tracker-cdn.net', 214, 'Kids iPad'],
  ['telemetry.smarttv-metrics.com', 188, 'Living-room TV'],
  ['pixel.adsync-network.io', 131, 'Pixel 8'],
  ['metrics.appstats-collector.net', 96, 'Kitchen tablet'],
  ['beacon.clickmeter-cdn.com', 72, 'Work laptop'],
] as const;

export function dnsLog(c: DnsMockCtx, limit: number): DnsLog {
  const sec = mainDnsmasq(c.running);
  const enabled = queryLogActive(sec);
  if (!enabled) return { enabled, entries: [], top_blocked: [] };
  const filtering = filteringActive(sec);
  const online = CLIENTS.filter((x) => x.link.kind !== 'offline');
  const ipOf = (name: string) => CLIENTS.find((x) => x.name === name)?.ip ?? online[0]!.ip;
  const entries: DnsLogEntry[] = [];
  const last = c.now - (c.now % 5);
  for (let i = 0; i < limit; i++) {
    const t = last - i * 5;
    const n = Math.floor(t / 5);
    const [domain, blocked] = LOOKUPS[n % LOOKUPS.length]!;
    const client = online[hash(`dns${n}`) % online.length]!;
    entries.push({
      t,
      client: client.ip,
      type: n % 3 === 0 ? 'AAAA' : 'A',
      domain,
      result: blocked && filtering ? 'blocked' : n % 4 === 0 ? 'cached' : 'allowed',
    });
  }
  const grow = (c.now - midnight(c.now)) / (14 * 3600);
  return {
    enabled,
    entries,
    top_blocked: filtering
      ? TOP.map(([domain, count, who]) => ({
          domain,
          count: Math.max(1, Math.round(count * grow)),
          client: ipOf(who),
        }))
      : [],
  };
}

/* ── statistics (#294) ───────────────────────────────────────────────── */

/** A day's lookups by hour (evening peak), the shape of the board's chart. */
const HOURLY = [
  320, 210, 140, 90, 70, 60, 80, 180, 520, 640, 610, 580, 700, 690, 620, 650, 760, 900, 1100, 1320, 1480,
  1350, 980, 620,
];
const LOOKED_UP: [string, number][] = [
  ['connectivity-check.example.net', 1204],
  ['www.wikipedia.org', 988],
  ['api.climate-cloud.example', 742],
  ['mail.office-suite.example', 610],
  ['cdn.shop-checkout.net', 455],
  ['updates.example-os.com', 391],
  ['pool.ntp.org', 288],
  ['video.streaming-cdn.example', 240],
  ['photos.cloud-backup.example', 166],
  ['news.daily-paper.example', 98],
];
/** Busiest devices: share of the lookups, and of their own lookups blocked. */
const BUSY: [name: string, share: number, blocked: number][] = [
  ['Living-room TV', 0.2, 0.3],
  ['Kids iPad', 0.15, 0.21],
  ['Work laptop', 0.13, 0.08],
  ['Pixel 8', 0.1, 0.12],
  ['Kitchen tablet', 0.06, 0.1],
  ['Sonos kitchen', 0.045, 0.05],
];

export function dnsStats(c: DnsMockCtx, range: DnsRange, client?: string): DnsInsights {
  const sec = mainDnsmasq(c.running);
  const enabled = queryLogActive(sec);
  const share = filteringActive(sec) ? 0.154 : 0;
  const empty: DnsInsights = {
    enabled,
    range,
    buckets: [],
    lookups: 0,
    blocked: 0,
    cached: 0,
    devices: 0,
    top_domains: [],
    top_blocked: [],
    top_clients: [],
  };
  const hour0 = c.now - (c.now % 3600);
  const hours = Array.from({ length: 24 }, (_, i) => {
    const t = hour0 - (23 - i) * 3600;
    const q = HOURLY[new Date(t * 1000).getHours()]!;
    const b = Math.round(q * share);
    return { t, allowed: q - b, blocked: b };
  });
  if (!enabled) return { ...empty, buckets: hours.map((b) => ({ ...b, allowed: 0, blocked: 0 })) };
  const day = HOURLY.reduce((a, b) => a + b, 0);
  const buckets =
    range === '7d'
      ? Array.from({ length: 7 }, (_, i) => {
          const t = midnight(c.now) - (6 - i) * 86400;
          const q = Math.round(
            day * (i === 6 ? (c.now - midnight(c.now)) / 86400 : 0.9 + (hash(`d${t}`) % 20) / 100),
          );
          const b = Math.round(q * share);
          return { t, allowed: q - b, blocked: b };
        })
      : hours;
  const lookups = buckets.reduce((n, b) => n + b.allowed + b.blocked, 0);
  const blocked = buckets.reduce((n, b) => n + b.blocked, 0);
  const scale = range === '7d' ? 6 : (c.now - midnight(c.now)) / (14 * 3600);
  const n = (x: number) => Math.max(1, Math.round(x * scale));
  const online = CLIENTS.filter((x) => x.link.kind !== 'offline');
  const ipOf = (name: string) => CLIENTS.find((x) => x.name === name)?.ip ?? online[0]!.ip;
  const total = range === '7d' ? lookups : Math.round(day * ((c.now - midnight(c.now)) / 86400));
  const out: DnsInsights = {
    enabled,
    range,
    buckets,
    lookups,
    blocked,
    cached: Math.round(lookups * 0.41),
    devices: Math.max(1, online.length - 2),
    top_domains: LOOKED_UP.map(([domain, count]) => ({ domain, count: n(count) })),
    top_blocked: share
      ? TOP.map(([domain, count, who]) => ({ domain, count: n(count), client: ipOf(who) }))
      : [],
    top_clients: BUSY.map(([name, s, k], i) => ({
      client: CLIENTS.find((x) => x.name === name)?.ip ?? online[i % online.length]!.ip,
      count: Math.max(1, Math.round(total * s)),
      blocked: share ? Math.round(total * s * k) : 0,
    })),
  };
  if (client !== undefined) {
    const row = out.top_clients.find((x) => x.client === client);
    const k = row && row.count ? row.blocked / row.count : 0;
    const weight = row ? row.count / Math.max(1, total) : 0;
    out.device = {
      client,
      lookups: row?.count ?? 0,
      blocked: row?.blocked ?? 0,
      ...(row ? { last: { t: c.now - 40, domain: LOOKED_UP[hash(client) % LOOKED_UP.length]![0] } } : {}),
      buckets: hours.map((b) => {
        const q = Math.round((b.allowed + b.blocked) * weight);
        return { t: b.t, allowed: q - Math.round(q * k), blocked: Math.round(q * k) };
      }),
      top_domains: row
        ? LOOKED_UP.slice(hash(client) % 4, (hash(client) % 4) + 5).map(([domain, cnt]) => ({
            domain,
            count: Math.max(1, Math.round(cnt * weight * 2)),
          }))
        : [],
      top_blocked:
        row && share
          ? TOP.slice(0, 4).map(([domain, cnt]) => ({
              domain,
              count: Math.max(1, Math.round(cnt * weight * 2)),
            }))
          : [],
    };
  }
  return out;
}

/* ── writes ──────────────────────────────────────────────────────────── */

function dohBuild(o: Ops, cfg: Configs, doh: { url: string; bootstrap: string[] }[]) {
  if (cfg['https-dns-proxy']?.config || doh.length) o.ensure('https-dns-proxy', 'main', 'config', DOH_MAIN);
  for (const s of sections(cfg, 'https-dns-proxy', 'https-dns-proxy'))
    if (!DOH_SECTIONS.includes(s['.name'])) o.remove('https-dns-proxy', s['.name']);
  DOH_SECTIONS.forEach((name, i) => {
    const p = doh[i];
    if (p)
      o.ensure('https-dns-proxy', 'https-dns-proxy', name, {
        resolver_url: p.url,
        bootstrap_dns: p.bootstrap.join(','),
        listen_addr: '127.0.0.1',
        listen_port: String(DOH_PORTS[i]),
      });
    else o.remove('https-dns-proxy', name);
  });
}

export function upstreamOps(cfg: Configs, req: DnsUpstreamSet): Built {
  const sec = mainDnsmasq(cfg);
  if (!sec) return { ok: false, fields: { dhcp: 'not-found' } };
  const f: Record<string, string> = {};
  let doh: { url: string; bootstrap: string[] }[] = [];
  let servers: string[] = [];
  if (req?.mode === 'encrypted') {
    const asked = req.doh?.length ? req.doh : DEFAULT_DOH.map((id) => ({ id }));
    if (asked.length > DOH_PORTS.length) f.doh = 'too-many';
    else
      asked.forEach((p, i) => {
        if (p.id === 'custom') {
          if (!isUrl(p.url) || !p.url.startsWith('https://')) f[`doh.${i}.url`] = 'bad-value';
          if (!p.bootstrap?.length) f[`doh.${i}.bootstrap`] = 'required';
          else p.bootstrap.forEach((b, j) => !IPV4.test(b) && (f[`doh.${i}.bootstrap.${j}`] = 'bad-value'));
          doh.push({ url: p.url, bootstrap: p.bootstrap ?? [] });
        } else if (PROVIDERS[p.id]) doh.push(PROVIDERS[p.id]);
        else f[`doh.${i}.id`] = 'bad-value';
      });
    servers = DOH_PORTS.slice(0, doh.length).map((p) => `127.0.0.1#${p}`);
  } else if (req?.mode === 'custom') {
    servers = req.servers ?? [];
    if (!servers.length) f.servers = 'required';
    else if (servers.length > MAX_SERVERS) f.servers = 'too-many';
    else
      servers.forEach((s, i) => {
        const m = /^([0-9.]+)(#(\d{1,5}))?$/.exec(s);
        if (
          !m ||
          !IPV4.test(m[1]!) ||
          (m[3] && (+m[3] < 1 || +m[3] > 65535)) ||
          /^127\.0\.0\.1#505[34]$/.test(s)
        )
          f[`servers.${i}`] = 'bad-value';
      });
  } else if (req?.mode !== 'provider') f.mode = 'bad-value';
  if (Object.keys(f).length) return { ok: false, fields: f };
  if (req.mode !== 'encrypted') doh = [];
  const o = new Ops(cfg);
  o.set('dhcp', sec['.name'], {
    noresolv: req.mode === 'provider' ? '' : '1',
    server: [...list(sec.server).filter((s) => s.includes('/')), ...servers],
  });
  dohBuild(o, cfg, doh);
  return { ok: true, ops: o.ops };
}

export function filteringOps(cfg: Configs, req: DnsFilteringSet): Built {
  const f: Record<string, string> = {};
  const sec = mainDnsmasq(cfg);
  for (const k of ['enabled', 'query_log', 'rebind_protection'] as const)
    if (req[k] !== undefined && typeof req[k] !== 'boolean') f[k] = 'bad-value';
  if (req.schedule !== undefined && !SCHEDULES.includes(req.schedule)) f.schedule = 'bad-value';
  if (req.update_at !== undefined && !HHMM.test(req.update_at)) f.update_at = 'bad-value';
  let allow: string[] | undefined;
  if (req.allow !== undefined) {
    if (!Array.isArray(req.allow)) f.allow = 'bad-value';
    else if (req.allow.length > MAX_ALLOW) f.allow = 'too-many';
    else {
      allow = [];
      req.allow.forEach((a, i) => {
        const d = domainOf(a);
        if (!d) f[`allow.${i}`] = 'bad-value';
        else if (!allow!.includes(d)) allow!.push(d);
      });
    }
  }
  if (Object.keys(f).length) return { ok: false, fields: f };
  const o = new Ops(cfg);
  const v: Values = {};
  if (req.enabled !== undefined) v.filtering = req.enabled ? '1' : '0';
  if (req.schedule !== undefined) v.schedule = req.schedule;
  if (req.update_at !== undefined) v.update_at = req.update_at;
  if (allow) v.allow = allow;
  if (Object.keys(v).length) o.ensure('orbo', 'dns', 'dns', v);
  if (sec) {
    const d: Values = {};
    if (req.enabled !== undefined)
      d.serversfile = req.enabled
        ? serversPath(sec)
        : filteringActive(sec)
          ? ''
          : (str(sec.serversfile) ?? '');
    if (req.query_log === true) Object.assign(d, { logqueries: '1', logfacility: QUERY_LOG });
    else if (req.query_log === false && sec.logfacility === QUERY_LOG)
      Object.assign(d, { logqueries: '', logfacility: '' });
    if (req.rebind_protection !== undefined) d.rebind_protection = req.rebind_protection ? '1' : '0';
    o.set('dhcp', sec['.name'], d);
  }
  return { ok: true, ops: o.ops };
}

function newListId(name: string, taken: Set<string>) {
  const slug =
    name
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, '_')
      .replace(/^_+|_+$/g, '')
      .slice(0, 24) || 'list';
  let id = `dnsl_${slug}`;
  for (let n = 2; taken.has(id); n++) id = `dnsl_${slug}_${n}`;
  taken.add(id);
  return id;
}

export function listsOps(cfg: Configs, lists: BlocklistSet[]): Built {
  if (!Array.isArray(lists)) return { ok: false, fields: { lists: 'required' } };
  if (lists.length > MAX_LISTS) return { ok: false, fields: { lists: 'too-many' } };
  const f: Record<string, string> = {};
  const urls = new Set<string>();
  lists.forEach((l, i) => {
    const k = `lists.${i}`;
    if (typeof l?.name !== 'string' || !l.name.trim() || l.name.length > 64)
      f[`${k}.name`] = typeof l?.name === 'string' && l.name.length > 64 ? 'too-long' : 'required';
    if (!isUrl(l?.url)) f[`${k}.url`] = l?.url ? 'bad-value' : 'required';
    else if (urls.has(l.url)) f[`${k}.url`] = 'exists';
    else urls.add(l.url);
    if (l?.enabled !== undefined && typeof l.enabled !== 'boolean') f[`${k}.enabled`] = 'bad-value';
    if (l?.id && !/^[A-Za-z0-9_]+$/.test(l.id)) f[`${k}.id`] = 'bad-value';
  });
  if (Object.keys(f).length) return { ok: false, fields: f };
  const have = new Set(listsOf(cfg).map((l) => l.id));
  const taken = new Set(Object.keys(cfg.orbo ?? {}));
  const o = new Ops(cfg);
  const ids = lists.map((l) => {
    const id = l.id && have.has(l.id) ? l.id : newListId(l.name, taken);
    o.ensure('orbo', 'dns_list', id, {
      name: l.name.trim(),
      url: l.url,
      enabled: l.enabled === false ? '0' : '1',
    });
    return id;
  });
  for (const id of have) if (!ids.includes(id)) o.remove('orbo', id);
  for (const g of sections(cfg, 'orbo', 'dns_group')) {
    const left = list(g.list).filter((id) => ids.includes(id));
    if (left.length !== list(g.list).length) o.set('orbo', g['.name'], { list: left });
  }
  const all = sections(cfg, 'orbo');
  const natural = [
    ...all.filter((s) => s['.type'] === 'dns_list' && ids.includes(s['.name'])).map((s) => s['.name']),
    ...ids.filter((id) => !have.has(id)),
  ];
  if (natural.join() !== ids.join())
    o.ops.push({
      op: 'order',
      config: 'orbo',
      sections: [...all.filter((s) => s['.type'] !== 'dns_list').map((s) => s['.name']), ...ids],
    });
  return { ok: true, ops: o.ops };
}

export function groupOps(cfg: Configs, tag: string, lists: string[]): Built {
  const f: Record<string, string> = {};
  if (typeof tag !== 'string' || !TAG.test(tag)) f.tag = 'bad-value';
  const ids = new Set(listsOf(cfg).map((l) => l.id));
  if (!Array.isArray(lists)) f.lists = 'required';
  else if (lists.length > MAX_LISTS) f.lists = 'too-many';
  else lists.forEach((id, i) => !ids.has(id) && (f[`lists.${i}`] = 'not-found'));
  if (Object.keys(f).length) return { ok: false, fields: f };
  const o = new Ops(cfg);
  const name = `dnsg_${tag}`;
  if (!lists.length) o.remove('orbo', name);
  else o.ensure('orbo', 'dns_group', name, { tag, list: [...new Set(lists)] });
  return { ok: true, ops: o.ops };
}
