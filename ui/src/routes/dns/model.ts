// DNS & filtering screen (#55): plain-language text and change sets built from `orbo.dns status`, the
// query log and the `dhcp` config. Pure (no runes, no backend), so everything here is unit-tested.
//
// Everything network-affecting goes through `orbo.dns set*` (which stage into safe apply on the router)
// except the local domain, which `orbo.dns` does not own: it is `dhcp.<dnsmasq>.domain` (+ `local`),
// staged here as plain UCI ops through `orbo.apply`.
import type {
  BlocklistSet,
  ChangeOp,
  DhcpLease,
  DnsSchedule,
  DnsStatus,
  DnsUpstreamSet,
  DohProvider,
  DohProviderId,
  UciConfig,
  UciSection,
} from '$api';
import { t } from '$i18n';

export type Configs = Partial<Record<string, UciConfig>>;

/** Known DNS-over-HTTPS providers (the router has the same table, see router/lib/orbo/dns.uc). */
export const PROVIDERS: Record<
  Exclude<DohProviderId, 'custom'>,
  { name: string; url: string; bootstrap: string }
> = {
  quad9: { name: 'Quad9', url: 'https://dns.quad9.net/dns-query', bootstrap: '9.9.9.9' },
  cloudflare: { name: 'Cloudflare', url: 'https://cloudflare-dns.com/dns-query', bootstrap: '1.1.1.1' },
  google: { name: 'Google', url: 'https://dns.google/dns-query', bootstrap: '8.8.8.8' },
};
export const PROVIDER_IDS = Object.keys(PROVIDERS) as (keyof typeof PROVIDERS)[];

export const SCHEDULES: DnsSchedule[] = ['daily', 'weekly', 'manual'];

const n = (v: number) => v.toLocaleString('en-US');
export const num = n;

const opt = (s: UciSection | undefined, o: string): string | undefined => {
  const v = s?.[o];
  return typeof v === 'string' ? v : undefined;
};

const sectionsOf = (cfg: UciConfig | undefined, type?: string): UciSection[] =>
  Object.values(cfg ?? {})
    .filter((s) => !type || s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

/** The dnsmasq section orbo.dns uses (the first one). */
export const mainDnsmasq = (cfg: Configs): UciSection | undefined => sectionsOf(cfg.dhcp, 'dnsmasq')[0];

/* ── head and stats ──────────────────────────────────────────────────── */

const joinNames = (names: string[]) =>
  names.length > 1 ? t('dns.and', { a: names.slice(0, -1).join(', '), b: names.at(-1)! }) : (names[0] ?? '');

export function headline(s: DnsStatus): { title: string; body: string } {
  const up = s.upstream;
  const body =
    up.mode === 'encrypted' && up.doh.length
      ? t('dns.head.encrypted', { names: joinNames(up.doh.map((d) => d.name)) })
      : up.mode === 'custom' && up.servers.length
        ? t('dns.head.custom', { servers: joinNames(up.servers) })
        : t('dns.head.provider');
  return { title: s.filtering ? t('dns.head.on') : t('dns.head.off'), body };
}

export interface StatTile {
  label: string;
  value: string;
  sub: string;
}

/** Local "HH:MM" (or "HH:MM:SS") of Unix seconds, 24-hour like the rest of Orbo. */
export function clock(ts: number, seconds = false): string {
  const d = new Date(ts * 1000);
  const p = (x: number) => String(x).padStart(2, '0');
  return `${p(d.getHours())}:${p(d.getMinutes())}${seconds ? `:${p(d.getSeconds())}` : ''}`;
}

/** "today 04:12", "yesterday 04:12" or "Mon 04:12" relative to `now` (Unix seconds). */
export function when(ts: number, now: number): string {
  const day = (x: number) => {
    const d = new Date(x * 1000);
    d.setHours(0, 0, 0, 0);
    return d.getTime();
  };
  const diff = Math.round((day(ts) - day(now)) / 86_400_000);
  const time = clock(ts);
  if (diff === 0) return t('dns.when.today', { time });
  if (diff === -1) return t('dns.when.yesterday', { time });
  if (diff === 1) return t('dns.when.tomorrow', { time });
  const wd = new Date(ts * 1000).toLocaleDateString('en-US', { weekday: 'short' });
  return t('dns.when.day', { day: wd, time });
}

/**
 * The four tiles. The board's "Average lookup" is not measured by the router (dnsmasq has no latency
 * counter), so the fourth tile is the next list update instead.
 */
export function stats(s: DnsStatus, now: number): StatTile[] {
  const st = s.stats;
  const used = s.lists.filter((l) => l.status !== 'off');
  const queries: StatTile =
    st.source === 'none'
      ? { label: t('dns.stat.queries'), value: '—', sub: t('dns.stat.noCounters') }
      : {
          label: t('dns.stat.queries'),
          value: n(st.queries),
          sub: st.since ? t('dns.stat.since', { time: clock(st.since) }) : t('dns.stat.today'),
        };
  const blocked: StatTile =
    st.blocked === null
      ? { label: t('dns.stat.blocked'), value: '—', sub: t('dns.stat.needsLog') }
      : {
          label: t('dns.stat.blocked'),
          value: n(st.blocked),
          sub:
            st.queries > 0
              ? t('dns.stat.share', { pct: ((st.blocked / st.queries) * 100).toFixed(1) })
              : t('dns.stat.today'),
        };
  const domains: StatTile = {
    label: t('dns.stat.domains'),
    value: n(s.domains),
    sub: s.capped
      ? t('dns.stat.capped', { max: n(s.max_domains) })
      : used.length === 1
        ? t('dns.stat.fromOne')
        : t('dns.stat.from', { count: used.length }),
  };
  const next: StatTile =
    s.updating || s.queued
      ? { label: t('dns.stat.next'), value: t('dns.stat.updatingNow'), sub: t('dns.stat.updatingText') }
      : s.schedule === 'manual' || !s.next_update
        ? { label: t('dns.stat.next'), value: t('dns.stat.manual'), sub: t('dns.stat.manualText') }
        : {
            label: t('dns.stat.next'),
            value: when(s.next_update, now),
            sub: s.last_update ? t('dns.stat.last', { when: when(s.last_update, now) }) : t('dns.stat.never'),
          };
  return [queries, blocked, domains, next];
}

/* ── upstream ────────────────────────────────────────────────────────── */

/** `doh` argument for `setUpstream` from the instances shown (custom ones keep their URL). */
export function dohArg(list: Pick<DohProvider, 'id' | 'url' | 'bootstrap'>[]): DnsUpstreamSet['doh'] {
  return list.map((p) =>
    p.id === 'custom' ? { id: 'custom' as const, url: p.url, bootstrap: p.bootstrap } : { id: p.id },
  );
}

/** Splits "1.1.1.1, 9.9.9.9" or one per line. */
export const splitList = (s: string) =>
  s
    .split(/[\s,]+/)
    .map((x) => x.trim())
    .filter(Boolean);

/* ── blocklists ──────────────────────────────────────────────────────── */

const URL_RE = /^https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?(\/[A-Za-z0-9._~!$&()*+,;=:@%/?-]*)?$/;
export const isListUrl = (s: string) => s.length <= 512 && URL_RE.test(s);

/** A readable name for a list added by URL: its host, plus its file name when the host is generic. */
export function listName(url: string, taken: string[]): string {
  const m = /^https?:\/\/([^/:]+)(?::\d+)?(\/[^?#]*)?/.exec(url);
  const host = (m?.[1] ?? url).replace(/^www\./, '');
  const file = (m?.[2] ?? '')
    .split('/')
    .filter(Boolean)
    .at(-1)
    ?.replace(/\.(txt|list|hosts|conf)$/i, '');
  const generic = /(^|\.)(githubusercontent\.com|github\.io|gitlab\.com|codeberg\.page)$/.test(host);
  let name = (generic && file ? `${file} (${host.split('.')[0]})` : host).slice(0, 60);
  const base = name;
  for (let i = 2; taken.includes(name); i++) name = `${base} ${i}`;
  return name;
}

/** `setLists` argument: every list as it is, with `change` applied. */
export function listsArg(s: DnsStatus, change: (l: BlocklistSet[]) => BlocklistSet[]): BlocklistSet[] {
  return change(s.lists.map((l) => ({ id: l.id, name: l.name, url: l.url, enabled: l.enabled })));
}

export function listLine(l: DnsStatus['lists'][number], now: number): string {
  if (l.status === 'off') return l.enabled ? t('dns.list.notUsed') : t('dns.list.off');
  if (l.status === 'pending') return t('dns.list.pending');
  const count = t('dns.list.domains', { count: n(l.domains) });
  if (l.status === 'error')
    return t('dns.list.error', {
      why: t(`dns.list.why.${l.error ?? 'download-failed'}`),
      when: l.checked_at ? when(l.checked_at, now) : '—',
    });
  return l.updated_at ? t('dns.list.updated', { count, when: when(l.updated_at, now) }) : count;
}

export function scheduleOptions(at: string) {
  return SCHEDULES.map((s) => ({ value: s, label: t(`dns.schedule.${s}`, { time: at }) }));
}

/* ── allowlist ───────────────────────────────────────────────────────── */

const DOMAIN = /^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?(\.[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?)+$/;

/** Normalised domain, or null: lower-case, no trailing dot, at least two labels, not an IP. */
export function domainOf(s: string): string | null {
  let d = s.trim().toLowerCase();
  d = d.replace(/^https?:\/\//, '').replace(/[/?#].*$/, '');
  if (d.endsWith('.')) d = d.slice(0, -1);
  if (!d || d.length > 253 || !DOMAIN.test(d) || /^[0-9.]+$/.test(d)) return null;
  return d;
}

/* ── devices ─────────────────────────────────────────────────────────── */

/** IP → name, from the DHCP leases and the static leases (`dhcp.host`). */
export function deviceNames(leases: DhcpLease[] | undefined, cfg: Configs): Map<string, string> {
  const out = new Map<string, string>();
  for (const h of sectionsOf(cfg.dhcp, 'host')) {
    const ip = opt(h, 'ip');
    const name = opt(h, 'name');
    if (ip && name) out.set(ip, name);
  }
  for (const l of leases ?? [])
    if (l.ipaddr && l.hostname && !out.has(l.ipaddr)) out.set(l.ipaddr, l.hostname);
  return out;
}

/* ── local domain (dhcp) ─────────────────────────────────────────────── */

const LOCAL = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$/;
export const isLocalDomain = (s: string) => s.length <= 253 && LOCAL.test(s);

export const localDomain = (cfg: Configs) => opt(mainDnsmasq(cfg), 'domain') ?? '';

/**
 * Sets `domain` on the main dnsmasq and keeps `local '/<domain>/'` (names under it are never forwarded)
 * in step when it matched the old domain or was not set.
 */
export function localDomainOps(cfg: Configs, next: string): ChangeOp[] {
  const sec = mainDnsmasq(cfg);
  if (!sec) return [];
  const cur = opt(sec, 'domain') ?? '';
  if (next === cur) return [];
  const values: Record<string, string> = { domain: next };
  const local = opt(sec, 'local');
  if (local === undefined || local === `/${cur}/`) values.local = `/${next}/`;
  return [{ op: 'set', config: 'dhcp', section: sec['.name'], values }];
}

/* ── advanced details ────────────────────────────────────────────────── */

const q = (v: string) => `'${v.replace(/'/g, `'\\''`)}'`;

/** The sections this page reads and writes, as they would read in /etc/config. */
export function uciText(sections: (UciSection | undefined)[]): string {
  return sections
    .filter((s): s is UciSection => !!s)
    .map((s) => {
      const head = s['.anonymous'] ? `config ${s['.type']}` : `config ${s['.type']} ${q(s['.name'])}`;
      const lines = Object.entries(s)
        .filter(([k]) => !k.startsWith('.'))
        .flatMap(([k, v]) =>
          Array.isArray(v) ? v.map((x) => `\tlist ${k} ${q(String(x))}`) : [`\toption ${k} ${q(String(v))}`],
        );
      return [head, ...lines].join('\n');
    })
    .join('\n\n');
}

const DNSMASQ_KEYS = [
  'domain',
  'local',
  'rebind_protection',
  'rebind_localhost',
  'noresolv',
  'server',
  'serversfile',
  'logqueries',
  'logfacility',
];

export function advanced(cfg: Configs): { path: string; text: string }[] {
  const sec = mainDnsmasq(cfg);
  const dhcp = sec
    ? ({
        ...Object.fromEntries(Object.entries(sec).filter(([k]) => k.startsWith('.'))),
        ...Object.fromEntries(DNSMASQ_KEYS.filter((k) => sec[k] !== undefined).map((k) => [k, sec[k]])),
      } as UciSection)
    : undefined;
  const orbo = sectionsOf(cfg.orbo).filter((s) => ['dns', 'dns_list', 'dns_group'].includes(s['.type']));
  const doh = sectionsOf(cfg['https-dns-proxy']);
  return [
    { path: '/etc/config/dhcp', text: uciText([dhcp]) },
    { path: '/etc/config/orbo', text: uciText(orbo) },
    { path: '/etc/config/https-dns-proxy', text: uciText(doh) },
  ].filter((f) => f.text);
}

/* ── errors ──────────────────────────────────────────────────────────── */

/** Field error text for an orbo.dns code ("required", "bad-value", …). */
export const fieldError = (code: string | undefined) => (code ? t(`dns.error.${code}`) : undefined);
