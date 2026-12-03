// Tailscale screen (#209): plain-language helpers, no I/O.
import type { Feature, PackagesStatus, TailscalePeer, TailscaleStatus } from '$api';
import { t } from '$i18n';
import { formatSize } from '$lib/states/describe';

/** Same margin as the router's install check (orbo.packages SPACE_MARGIN). */
export const SPACE_MARGIN = 1.1;

/** The title above the page. */
export function headline(s: TailscaleStatus): string {
  if (!s.running) return t('ts.headline.off');
  switch (s.state) {
    case 'running':
      return s.peers.length
        ? t('ts.headline.on', { n: s.peers.filter((p) => p.online).length, total: s.peers.length })
        : t('ts.headline.onAlone');
    case 'needs-login':
      return t('ts.headline.login');
    case 'needs-approval':
      return t('ts.headline.approval');
    case 'stopped':
      return t('ts.headline.paused');
    default:
      return t('ts.headline.starting');
  }
}

export interface SpaceNote {
  /** false: the router will refuse the install. null: sizes unknown. */
  fits: boolean | null;
  need?: string;
  free?: string;
  /** Which Tailscale the router installs: the OpenWrt package, or Orbo's slim build (#230). */
  variant: 'stock' | 'small';
  /** The package `apk add` installs. */
  pkg: string;
  /** "30 MB": below this much free flash the slim build is chosen. */
  threshold: string;
}

/** Orbo's slim build keeps about 6.1 MB on the flash (docs/research/tailscale-small.md). */
export const SMALL_ESTIMATE = 6_100_000;

/** Will the package fit on the flash? From the feature's size and `packages.status().flash`. */
export function spaceNote(info: Feature | undefined, flash: PackagesStatus['flash'] | undefined): SpaceNote {
  const variant = info?.variant ?? 'stock';
  const pkg = info?.packages[0] ?? 'tailscale';
  const threshold = `${Math.round((info?.min_free ?? 30_000_000) / 1e6)} MB`;
  const need = info?.installed_size ?? info?.size ?? (variant === 'small' ? SMALL_ESTIMATE : undefined);
  const base = { variant, pkg, threshold };
  if (!need || !flash) return { ...base, fits: null, ...(need ? { need: formatSize(need) } : {}) };
  return {
    ...base,
    fits: need * SPACE_MARGIN <= flash.free,
    need: formatSize(need),
    free: formatSize(flash.free),
  };
}

/** "Online", "Last seen 2 days ago", "Offline". */
export function peerSeen(p: TailscalePeer, nowMs: number): string {
  if (p.online) return t('ts.peer.online');
  if (p.last_seen == null) return t('ts.peer.offline');
  const min = Math.max(0, Math.round((nowMs / 1000 - p.last_seen) / 60));
  if (min < 60) return t('ts.peer.seenMin', { n: Math.max(1, min) });
  const h = Math.round(min / 60);
  if (h < 48) return t('ts.peer.seenHours', { n: h });
  return t('ts.peer.seenDays', { n: Math.round(h / 24) });
}

/** The router's IPv4 Tailscale address first. */
export function mainIp(ips: string[]): string | undefined {
  return ips.find((ip) => !ip.includes(':')) ?? ips[0];
}

/** Turning this option on needs Orbo's firewall zone first (routes and exit node forward traffic). */
export function needsZone(s: TailscaleStatus, key: 'exit_node' | 'lan_routes' | 'accept_routes'): boolean {
  return key !== 'accept_routes' && s.firewall === 'none';
}

/** An auth key as Tailscale makes them. */
export const isAuthKey = (k: string) => /^tskey-[A-Za-z0-9_-]{8,200}$/.test(k.trim());
