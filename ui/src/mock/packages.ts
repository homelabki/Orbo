// packages (#68): the demo's `orbo.packages` beyond features, following router/ucode/orbo-packages.uc:
// the installed packages of the Packages board (no mesh packages, #138), three upgrades, a small
// feed catalogue to search, jobs that finish after a few seconds, one at a time, and the flash check.
import type {
  FeatureId,
  InstallEstimate,
  PackageFeed,
  PackageInfo,
  PackageJob,
  PackagesStatus,
} from '../api/types';
import type { ApiError } from '../api/errors';
// self-update (#225)
import type { OrboSelf } from '../api/types';
import { VERSION } from '../lib/version';

/** How long a mock apk job runs, ms. */
export const JOB_MS = 6000;
export const KiB = 1024;
const FLASH_TOTAL = 32 * 1024 * KiB;
/** Flash used by the base image and everything installed at the start (Packages board: 22.2 MB). */
const FLASH_BASE_USED = Math.round(22.2 * 1024 * KiB);

interface Pkg {
  name: string;
  version: string;
  description: string;
  size: number;
  /** In the image's own world. */
  rom?: boolean;
  /** In /etc/apk/world. */
  world?: boolean;
  blocked?: PackageInfo['blocked'];
  next?: string;
  /** Turns a feature on when installed. */
  feature?: FeatureId;
}

const p = (
  name: string,
  version: string,
  kb: number,
  description: string,
  extra: Partial<Pkg> = {},
): Pkg => ({ name, version, size: kb * KiB, description, ...extra });

/** Installed at the start (feature packages are added from the feature state). */
export const BASE: Pkg[] = [
  p('base-files', '1680-r29456', 62, 'Base files and scripts of OpenWrt', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('busybox', '1.37.0-r5', 410, 'Core utilities for embedded Linux', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('ca-bundle', '20250419-r1', 230, 'System CA certificates', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('dnsmasq-full', '2.91-r2', 172, 'DNS and DHCP server for your networks', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('dropbear', '2025.88-r1', 104, 'SSH server', {
    rom: true,
    world: true,
    blocked: 'required',
    next: '2025.89-r1',
  }),
  p('firewall4', '2025.10.03-r1', 58, 'Firewall based on nftables', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('fstools', '2025.02.20-r1', 46, 'Flash and overlay file system tools', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('kernel', '6.12.58-1-r1', 3400, 'Linux kernel', { rom: true, blocked: 'required' }),
  p('kmod-mt7915e', '6.12.58.2025.10.01-r1', 380, 'MediaTek MT7915e Wi-Fi driver', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('libc', '1.2.5-r4', 590, 'C library (musl)', { rom: true, blocked: 'required' }),
  p('logd', '2025.02.20-r1', 20, 'System log', { rom: true, world: true, blocked: 'required' }),
  p('luci', '25.282.41922', 12, 'LuCI web interface (collection)', { rom: true, world: true }),
  p('netifd', '2025.10.01-r1', 210, 'Network interface daemon', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('orbo', orboVersions().installed, 742, 'Orbo web interface', { world: true, blocked: 'in-use' }),
  p('procd', '2025.08.28-r1', 120, 'Init and service manager', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('rpcd', '2025.06.18-r1', 70, 'ubus RPC daemon', { rom: true, world: true, blocked: 'required' }),
  p('uci', '2025.07.04-r1', 18, 'Unified configuration interface', {
    rom: true,
    world: true,
    blocked: 'required',
  }),
  p('uhttpd', '2025.07.06-r1', 50, 'Small web server', { rom: true, world: true, blocked: 'required' }),
  p('wpad-basic-mbedtls', '2025.08.26-r2', 520, 'Wi-Fi security (WPA3)', {
    rom: true,
    world: true,
    blocked: 'required',
    next: '2025.10.12-r1',
  }),
  p('htop', '3.4.1-r1', 180, 'Interactive process viewer', { world: true }),
  p('tcpdump-mini', '4.99.5-r1', 330, 'Network packet capture (small build)', { world: true }),
];

/** Feature packages: installed when the feature is. */
export const FEATURE_PKGS: Pkg[] = [
  p('mwan3', '2.11.18-r1', 63, 'Dual WAN failover and load balancing', {
    world: true,
    next: '2.11.19-r1',
    feature: 'mwan3',
  }),
  p('sqm-scripts', '1.6.0-r3', 34, 'Smart queue management', {
    world: true,
    feature: 'sqm',
  }),
  p('wireguard-tools', '1.0.20250521-r1', 46, 'WireGuard VPN tools', {
    world: true,
    feature: 'wireguard',
  }),
  // router packages (#403)
  p('https-dns-proxy', '2025.06.22-r1', 41, 'DNS-over-HTTPS to Quad9 and Cloudflare', {
    world: true,
    feature: 'doh',
  }),
  // TV box port (#425)
  p('igmpproxy', '0.4-r1', 60, 'Multicast routing daemon', { world: true, feature: 'igmpproxy' }),
  p('nlbwmon', '2025.07.14-r1', 184, 'Per-device traffic history', { world: true, feature: 'nlbwmon' }),
  p('ddns-scripts', '2.8.2-r67', 80, 'Dynamic DNS client scripts', { world: true, feature: 'ddns' }),
  // casting and printers (#362)
  p('avahi-nodbus-daemon', '0.9_rc5-r1', 420, 'An mDNS/DNS-SD implementation (daemon)', {
    world: true,
    feature: 'reflector',
  }),
  // apps (#78)
  p('netifyd', '4.4.7-r1', 1168, 'Deep packet inspection: which apps use the network', {
    world: true,
    feature: 'netifyd',
  }),
  // banip (#364)
  p('banip', '1.9.2-r6', 920, 'Blocks addresses found on public lists', { world: true, feature: 'banip' }),
  // storage (#77)
  p('block-mount', '2025.10.06-r1', 30, 'Mounts USB drives when they are plugged in', {
    world: true,
    feature: 'storage',
  }),
  p('kmod-usb-storage', '6.12.47-r1', 30, 'USB drive support', { world: true, feature: 'storage' }),
  p('kmod-fs-vfat', '6.12.47-r1', 40, 'FAT drives', { world: true, feature: 'storage' }),
  p('kmod-fs-exfat', '6.12.47-r1', 50, 'exFAT drives', { world: true, feature: 'storage' }),
  p('kmod-fs-ext4', '6.12.47-r1', 220, 'ext4 drives', { world: true, feature: 'storage' }),
  p('kmod-fs-ntfs3', '6.12.47-r1', 200, 'NTFS drives', { world: true, feature: 'storage' }),
  p('ksmbd-server', '3.5.3-r1', 180, 'Windows file sharing (SMB) server', { world: true, feature: 'smb' }),
  p('minidlna', '1.3.3-r4', 400, 'Media server for TVs and consoles (DLNA)', {
    world: true,
    feature: 'dlna',
  }),
  // install space (#251)
  p('e2fsprogs', '1.47.3-r1', 1000, 'Format drives as ext4 (mkfs.ext4)', { world: true, feature: 'extroot' }),
  p('ubi-utils', '2.3.0-r1', 230, 'UBI volume tools (ubimkvol, ubirmvol)', { world: true, feature: 'ubi' }),
  // terminal (#202)
  p(
    'orbo-ttyd',
    '1.7.7-r1',
    1170,
    'ttyd for the Terminal page, with its libraries linked in (built by Orbo)',
    {
      world: true,
      feature: 'terminal',
    },
  ),
  // notifications (#253)
  p('msmtp', '1.8.26-r1', 160, 'Simple sendmail SMTP forwarding (with SSL support)', {
    world: true,
    feature: 'email',
  }),
  // Free (#425)
  p('map', '7', 140, 'MAP-E / MAP-T and Lightweight 4over6 configuration support', {
    world: true,
    feature: 'map',
  }),
  p('ds-lite', '9', 60, 'Dual-Stack Lite (DS-Lite) configuration support', {
    world: true,
    feature: 'dslite',
  }),
  // bridge mode (#232)
  p('relayd', '2024.02.26~ad0b25ad-r1', 24, 'Relay daemon: bridge a Wi-Fi uplink to the LAN ports', {
    world: true,
    feature: 'relayd',
  }),
  // mesh (#250)
  p(
    'wpad-mesh-mbedtls',
    '2025.08.26~ced4f5c4-r1',
    300,
    'IEEE 802.1x Auth/Supplicant with 802.11s mesh and SAE',
    {
      world: true,
      feature: 'mesh',
    },
  ),
  // mesh networks (#367)
  p('vxlan', '7', 142, 'Virtual eXtensible LAN config support', { world: true, feature: 'vxlan' }),
  // backups (#255)
  p('ccrypt', '1.11-r4', 40, 'Encrypt and decrypt files with a passphrase', {
    world: true,
    feature: 'backup-crypt',
  }),
  p('cifsmount', '7.0-r1', 380, 'Mount Windows (SMB) shares', { world: true, feature: 'backup-smb' }),
  p('openssh-sftp-client', '10.0_p1-r1', 4300, 'OpenSSH SFTP client', {
    world: true,
    feature: 'backup-sftp',
  }),
  // tailscale (#209): in the demo home from the start; left out of the flash figures (the board's 22.2 MB).
  p('orbo-tailscale', '1.106.3-r1', 6055, 'Tailscale for small routers (unofficial slim build by Orbo)', {
    world: true,
    feature: 'tailscale',
  }),
];

/** Other packages in the feeds the demo can find and install. */
export const CATALOG: Pkg[] = [
  p('nano', '8.4-r1', 220, 'Small, friendly text editor', { world: true }),
  p('iperf3', '3.19-r1', 150, 'Network throughput test tool', { world: true }),
  p('openvpn-mbedtls', '2.6.14-r1', 180, 'OpenVPN client for providers that only offer OpenVPN', {
    world: true,
  }),
  p('adblock-fast', '1.2.0-r1', 60, 'DNS-based ad blocking', { world: true }),
  p('ethtool', '6.15-r1', 260, 'Show and change Ethernet settings', { world: true }),
  p('fping', '5.3-r1', 30, 'Ping many hosts at once', { world: true }),
  p('bmon', '4.0-r6', 70, 'Bandwidth monitor in the terminal', { world: true }),
  p('luci-app-sqm', '25.282.41922', 20, 'LuCI pages for SQM', { world: true }),
  // install space (#210): big enough to fill the demo's flash past 90% (python3), or not to fit (node).
  p('python3', '3.13.7-r1', 7600, 'Python 3 interpreter (full)', { world: true }),
  p('node', '22.20.0-r1', 31000, 'Node.js JavaScript runtime', { world: true }),
];

/** A demo job: the effect is applied once it ends. */
export interface MockPkgJob {
  id: string;
  action: NonNullable<PackageJob['action']>;
  names: string[];
  startedAt: number;
  /** Feature installs go through the features job of the backend instead. */
  done?: boolean;
}

export interface MockPackages {
  /** Packages added (beyond BASE) and removed during the demo; versions after upgrades. */
  added: string[];
  removed: string[];
  upgraded: string[];
  jobs: MockPkgJob[];
  seq: number;
  listsAt?: number;
}

export const FEEDS: PackageFeed[] = [
  {
    name: 'core',
    url: 'https://downloads.openwrt.org/releases/25.12.0/targets/mediatek/filogic/packages/packages.adb',
    orbo: false,
  },
  {
    name: 'base',
    url: 'https://downloads.openwrt.org/releases/25.12.0/packages/aarch64_cortex-a53/base/packages.adb',
    orbo: false,
  },
  {
    name: 'packages',
    url: 'https://downloads.openwrt.org/releases/25.12.0/packages/aarch64_cortex-a53/packages/packages.adb',
    orbo: false,
  },
  {
    name: 'luci',
    url: 'https://downloads.openwrt.org/releases/25.12.0/packages/aarch64_cortex-a53/luci/packages.adb',
    orbo: false,
  },
  { name: 'orbo', url: 'https://homelabki.github.io/Orbo/feed/packages.adb', orbo: true },
];

export const fresh = (): MockPackages => ({ added: [], removed: [], upgraded: [], jobs: [], seq: 0 });

const ALL = [...BASE, ...FEATURE_PKGS, ...CATALOG];
const byName = (n: string) => ALL.find((x) => x.name === n);

/** Names installed now. */
export function installedNames(st: MockPackages, features: Record<string, boolean>): string[] {
  const out = new Set(BASE.map((x) => x.name));
  for (const f of FEATURE_PKGS) if (features[f.feature!]) out.add(f.name);
  // mesh (#250): wpad-mesh-mbedtls replaced the stock wpad.
  if (features.mesh) out.delete('wpad-basic-mbedtls');
  for (const n of st.added) out.add(n);
  for (const n of st.removed) out.delete(n);
  return [...out].sort();
}

function view(x: Pkg, st: MockPackages, installed: boolean): PackageInfo {
  const out: PackageInfo = { name: x.name, version: x.version, installed, description: x.description };
  if (!installed) return out;
  out.installed_size = x.size;
  if (x.next) {
    if (st.upgraded.includes(x.name)) out.version = x.next;
    else out.new_version = x.next;
  }
  // self-update (#225): Settings › About upgrades orbo itself.
  if (x.name === 'orbo' && st.upgraded.includes('orbo')) out.version = orboVersions().next;
  out.user = !!x.world && !x.rom;
  if (x.blocked) out.blocked = x.blocked;
  return out;
}

export function installedInfos(st: MockPackages, features: Record<string, boolean>): PackageInfo[] {
  return installedNames(st, features).map((n) => view(byName(n)!, st, true));
}

export function flashUsed(st: MockPackages, features: Record<string, boolean>): number {
  // apps (#78): netifyd is in the demo home from the start, inside the board's 22.2 MB.
  const start = new Set([
    ...BASE.map((x) => x.name),
    'mwan3',
    'sqm-scripts',
    'wireguard-tools',
    'netifyd',
    'orbo-tailscale',
  ]);
  let used = FLASH_BASE_USED;
  const now = new Set(installedNames(st, features));
  for (const x of ALL) {
    if (now.has(x.name) && !start.has(x.name)) used += x.size;
    if (!now.has(x.name) && start.has(x.name)) used -= x.size;
  }
  return used;
}

export function status(
  st: MockPackages,
  features: Record<string, boolean>,
  start: number,
  job?: PackageJob,
): PackagesStatus {
  const infos = installedInfos(st, features);
  const used = flashUsed(st, features);
  const out: PackagesStatus = {
    installed: infos.length,
    user: infos.filter((x) => x.user).length,
    upgradable: infos.filter((x) => x.new_version).length,
    flash: { total: FLASH_TOTAL, used, free: FLASH_TOTAL - used },
    feeds: FEEDS,
    orbo_feed: true,
    // Lists fetched at 06:00 on the demo's day (Packages board), or by "Check for updates".
    lists_at: Math.floor((st.listsAt ?? sixAm(start)) / 1000),
  };
  if (job) out.job = job;
  return out;
}

function sixAm(start: number): number {
  const d = new Date(start);
  d.setHours(6, 0, 0, 0);
  return d.getTime() > start ? d.getTime() - 86_400_000 : d.getTime();
}

export function search(st: MockPackages, features: Record<string, boolean>, query: string): PackageInfo[] {
  const q = query.toLowerCase();
  const now = new Set(installedNames(st, features));
  return ALL.filter((x) => x.name.toLowerCase().includes(q))
    .sort((a, b) => a.name.localeCompare(b.name))
    .map((x) => view(x, st, now.has(x.name)));
}

type Issue = Pick<ApiError, 'kind' | 'message' | 'fields'>;

/* install space (#210) */
/**
 * `orbo.packages estimate`: like `apk add --simulate -v` against `df /overlay`. `extra` sizes
 * packages the demo catalogue lacks (a feature's own size), and they count as not installed.
 */
export function estimate(
  st: MockPackages,
  features: Record<string, boolean>,
  names: string[],
  extra: Record<string, number> = {},
): InstallEstimate | Issue {
  const now = new Set(installedNames(st, features));
  const install: string[] = [];
  let needed = 0;
  for (const n of names) {
    const x = byName(n) ?? (n in extra ? { size: extra[n]! } : undefined);
    if (!x)
      return {
        kind: 'invalid',
        message: `ERROR: unable to select packages: ${n} (no such package)`,
        fields: { packages: 'not-found' },
      };
    if (!now.has(n)) {
      needed += x.size;
      install.push(n);
    }
  }
  const used = flashUsed(st, features);
  const free = FLASH_TOTAL - used;
  return {
    install,
    needed,
    total: FLASH_TOTAL,
    used,
    free,
    percent_now: Math.floor((used * 100) / FLASH_TOTAL),
    percent_after: Math.floor(((used + needed) * 100) / FLASH_TOTAL),
    fits: needed * 1.1 <= free,
  };
}
/* /install space (#210) */

/** Checks an add/upgrade like `apk add --simulate -v` plus the flash check: null when fine. */
export function addIssue(st: MockPackages, features: Record<string, boolean>, names: string[]): Issue | null {
  const e = estimate(st, features, names);
  if (!('fits' in e)) return e;
  if (!e.fits) return { kind: 'invalid', message: 'Not enough free flash', fields: { packages: 'no-space' } };
  return null;
}

export function namesIssue(names: unknown, allowEmpty = false): Issue | null {
  if (!Array.isArray(names) || (!allowEmpty && names.length === 0))
    return { kind: 'invalid', message: 'bad package list', fields: { packages: 'required' } };
  if (names.length > 20)
    return { kind: 'invalid', message: 'bad package list', fields: { packages: 'too-many' } };
  const i = names.findIndex((n) => typeof n !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._+-]{0,99}$/.test(n));
  return i >= 0
    ? { kind: 'invalid', message: 'bad package list', fields: { [`packages.${i}`]: 'bad-name' } }
    : null;
}

export function removeIssue(
  st: MockPackages,
  features: Record<string, boolean>,
  names: string[],
): Issue | null {
  const infos = installedInfos(st, features);
  for (const [i, n] of names.entries()) {
    const x = infos.find((y) => y.name === n);
    if (!x)
      return {
        kind: 'invalid',
        message: `${n} is not installed`,
        fields: { [`packages.${i}`]: 'not-found' },
      };
    if (x.blocked)
      return {
        kind: 'invalid',
        message: `${n} cannot be removed`,
        fields: { [`packages.${i}`]: 'not-allowed' },
      };
  }
  return null;
}

/** The job's view at `t`; applies its effect the first time it is seen finished. */
export function jobView(
  st: MockPackages,
  j: MockPkgJob,
  t: number,
  features: Record<string, boolean>,
): PackageJob {
  const prog = Math.min(1, Math.max(0, (t - j.startedAt) / JOB_MS));
  const verb = {
    install: 'Installing',
    add: 'Installing',
    remove: 'Purging',
    upgrade: 'Upgrading',
    update: '',
  }[j.action];
  const names =
    j.action === 'upgrade' && !j.names.length
      ? installedInfos(st, features)
          .filter((x) => x.new_version)
          .map((x) => x.name)
      : j.names;
  const lines =
    j.action === 'update'
      ? FEEDS.map((f) => `fetch ${f.url}`).concat(['OK: 9876 distinct packages available'])
      : names.map(
          (n, i) =>
            `(${i + 1}/${names.length}) ${verb} ${n} (${byName(n)?.next ?? (n === 'orbo' ? orboVersions().next : byName(n)?.version) ?? ''})`,
        );
  if (prog >= 1 && !j.done) {
    j.done = true;
    if (j.action === 'add')
      for (const n of j.names) {
        st.removed = st.removed.filter((x) => x !== n);
        if (!st.added.includes(n)) st.added.push(n);
        const f = byName(n)?.feature;
        if (f) features[f] = true;
      }
    if (j.action === 'remove')
      for (const n of j.names) {
        st.added = st.added.filter((x) => x !== n);
        if (!st.removed.includes(n)) st.removed.push(n);
        const f = byName(n)?.feature;
        if (f) features[f] = false;
      }
    if (j.action === 'upgrade') for (const n of names) if (!st.upgraded.includes(n)) st.upgraded.push(n);
    if (j.action === 'update') st.listsAt = t;
  }
  const shown = prog >= 1 ? lines.length : Math.max(1, Math.floor(prog * lines.length));
  return {
    id: j.id,
    action: j.action,
    packages: j.names,
    started: Math.floor(j.startedAt / 1000),
    state: prog >= 1 ? 'done' : 'running',
    progress: Math.round(prog * 100) / 100,
    log: prog >= 1 && j.action !== 'update' ? [...lines, 'OK'] : lines.slice(0, shown),
  };
}

/* ── self-update (#225): Orbo against its feed (orbo.packages self) ──── */

/** SHA-256 of keys/orbo.pem's DER form, the release key (docs/ci.md › Signing key). */
export const ORBO_KEY_FINGERPRINT = 'f876b08371c8bb1748764e96b1ce3c40a749b2be8e055e29371907c106315710';

/** The demo runs this build's version; the feed has the next patch release. */
export function orboVersions(version = VERSION): { installed: string; next: string } {
  const m = /^(\d+)\.(\d+)\.(\d+)/.exec(version);
  const next = m ? `${m[1]}.${m[2]}.${Number(m[3]) + 1}` : '1.0.1';
  return { installed: `${m ? m[0] : '1.0.0'}-r1`, next: `${next}-r1` };
}

/** `self` in the demo: an update until the demo upgrades orbo; feed and key installed. */
export function selfView(st: MockPackages, start: number, job?: PackageJob): OrboSelf {
  const v = orboVersions();
  const done = st.upgraded.includes('orbo');
  const out: OrboSelf = {
    installed: done ? v.next : v.installed,
    feed: true,
    key: true,
    fingerprint: ORBO_KEY_FINGERPRINT,
    lists_at: Math.floor((st.listsAt ?? sixAm(start)) / 1000),
  };
  if (!done) out.available = v.next;
  if (job) out.job = job;
  return out;
}
