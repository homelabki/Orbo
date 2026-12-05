// firmware (#252): the demo's `orbo.firmware`, following router/lib/orbo/asu.uc and
// router/ucode/orbo-firmware.uc. Time-driven like the speed test: a check takes CHECK_S seconds of
// the mock's clock; a build goes through the server's queue, the build, the download and the
// checks, then leaves a checked image in the system upload slot (source "asu"), so Maintenance
// installs it like an uploaded one.
import type { FirmwarePlan, FirmwareStatus } from '../api/types';
import { BOARD } from './fixtures/router';
import type { MockSystem } from './system';
import { UPLOAD_MAX } from './system';

export const SERVER = 'https://sysupgrade.openwrt.org';
export const TARGET_VERSION = '25.12.6';
export const TARGET_REVISION = 'r32802-3e5d6c1a29';
const PROFILE = BOARD.board_name.replace(/,/g, '_');
const IMAGE = `openwrt-${TARGET_VERSION}-mediatek-filogic-${PROFILE}-squashfs-sysupgrade.itb`;
const ESTIMATE = 9_830_400;
const IMAGE_SIZE = 11_403_264;
const SHA = '6f1d2c9a4b7e0358c1aa92e4d0f6b3c87e5a1d9024bb6c3f8e7d1a0c5b9e2f47';
const HASH = 'c3a9e1f0b27d4c58';

/** Phase boundaries of a demo build, seconds after `build`. */
export const CHECK_S = 2;
const QUEUED_S = 5;
const BUILT_S = 12;
const DOWNLOADED_S = 16;
export const BUILD_S = 17;

export interface MockFirmware {
  action?: 'check' | 'build';
  version?: string;
  /** ms */
  started?: number;
  cancelledAt?: number;
  /** A build that reached `ready` put its image in the upload slot once. */
  delivered?: boolean;
}

const DEFAULTS = [
  'apk-mbedtls',
  'base-files',
  'ca-bundle',
  'dnsmasq',
  'dropbear',
  'firewall4',
  'fstools',
  'kmod-mt7915e',
  'kmod-mt7981-firmware',
  'libc',
  'logd',
  'mtd',
  'netifd',
  'nftables',
  'odhcp6c',
  'odhcpd-ipv6only',
  'ppp',
  'ppp-mod-pppoe',
  'procd-ujail',
  'uci',
  'uclient-fetch',
  'urandom-seed',
  'urngd',
  'wpad-basic-mbedtls',
];

/** What Orbo pulled in, plus what the demo user installed: built into the image. */
function added(installed: Record<string, boolean>): string[] {
  const out = [
    'https-dns-proxy',
    'mwan3',
    'pppoe-discovery',
    'px5g-mbedtls',
    'rpcd',
    'rpcd-mod-file',
    'rpcd-mod-iwinfo',
    'rpcd-mod-luci',
    'rpcd-mod-rpcsys',
    'rpcd-mod-ucode',
    'sqm-scripts',
    'uhttpd',
    'uhttpd-mod-ubus',
    'ucode-mod-fs',
    'ucode-mod-socket',
    'ucode-mod-uci',
    'ucode-mod-uclient',
    'ucode-mod-ubus',
    'ucode-mod-uloop',
    'wireguard-tools',
    'luci',
  ];
  if (installed.nlbwmon) out.push('nlbwmon');
  if (installed.ddns) out.push('ddns-scripts');
  if (installed.upnp) out.push('miniupnpd-nftables');
  if (installed.openvpn) out.push('openvpn-mbedtls');
  if (installed.netifyd) out.push('netifyd');
  if (installed.tailscale) out.push('kmod-tun');
  return out.sort();
}

export function plan(installed: Record<string, boolean>, version: string): FirmwarePlan {
  const add = added(installed);
  return {
    version,
    versions: [TARGET_VERSION],
    revision: TARGET_REVISION,
    current: { version: BOARD.release.version, revision: BOARD.release.revision },
    up_to_date: false,
    target: BOARD.release.target,
    profile: PROFILE,
    image: IMAGE,
    estimate: ESTIMATE,
    ram_max: UPLOAD_MAX,
    packages: [...DEFAULTS, ...add].sort(),
    added: add,
    missing: [],
    renamed: [],
    // Orbo's own feed: reinstalled after the upgrade (orbo-ttyd #284).
    reinstall: [
      'orbo',
      ...(installed.tailscale ? ['orbo-tailscale'] : []),
      ...(installed.terminal ? ['orbo-ttyd'] : []),
    ],
    reinstall_auto: true,
    server: SERVER,
  };
}

const base = (): Omit<FirmwareStatus, 'state'> => ({
  current: {
    version: BOARD.release.version,
    revision: BOARD.release.revision,
    target: BOARD.release.target,
    board: BOARD.board_name,
  },
  ram_max: UPLOAD_MAX,
});

/** Validation of `check`/`build` arguments, like the plugin: a field code, or null. */
export function versionIssue(version: unknown, required: boolean): string | null {
  if (version === undefined || version === '') return required ? 'required' : null;
  if (typeof version !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$/.test(version)) return 'bad-value';
  return null;
}

export function running(fw: MockFirmware, t: number): boolean {
  const s = status(fw, null, t, {}).state;
  return s === 'checking' || s === 'building' || s === 'downloading' || s === 'verifying';
}

/**
 * The status at `t` (ms). Once a build is ready its image goes to the system upload slot (once);
 * when that image is gone (another upload, cancel, flashed) `ready` reads `checked`. Without
 * `sys`, no side effect (just the state).
 */
export function status(
  fw: MockFirmware,
  sys: MockSystem | null,
  t: number,
  installed: Record<string, boolean>,
): FirmwareStatus {
  if (!fw.action || fw.started === undefined) return { state: 'idle', ...base() };
  const version = fw.version ?? TARGET_VERSION;
  const s = ((fw.cancelledAt ?? t) - fw.started) / 1000;
  const started = Math.floor(fw.started / 1000);
  const out: FirmwareStatus = { state: 'checking', action: fw.action, started, ...base() };
  if (version !== TARGET_VERSION) {
    if (s < CHECK_S) return out;
    return {
      ...out,
      state: 'failed',
      finished: started + CHECK_S,
      error: {
        code: 'no-version',
        message: `No version to upgrade ${BOARD.release.version} to`,
        params: { version },
      },
    };
  }
  if (s < CHECK_S) return out;
  out.plan = plan(installed, version);
  if (fw.action === 'check') return { ...out, state: 'checked', finished: started + CHECK_S };

  const image = {
    name: IMAGE,
    size: IMAGE_SIZE,
    sha256: SHA,
    version,
    revision: TARGET_REVISION,
    hash: HASH,
  };
  let st: FirmwareStatus;
  if (s < QUEUED_S)
    st = { ...out, state: 'building', build: { status: 'queued', hash: HASH, queue: s < 3.5 ? 2 : 1 } };
  else if (s < BUILT_S)
    st = {
      ...out,
      state: 'building',
      build: { status: 'building', hash: HASH, step: s < 8 ? 'downloading_imagebuilder' : 'building_image' },
    };
  else if (s < DOWNLOADED_S) {
    const received = Math.round((IMAGE_SIZE * (s - BUILT_S)) / (DOWNLOADED_S - BUILT_S));
    st = {
      ...out,
      state: 'downloading',
      build: { status: 'building', hash: HASH, step: 'done' },
      image,
      progress: { received, total: IMAGE_SIZE },
    };
  } else if (s < BUILD_S)
    st = { ...out, state: 'verifying', build: { status: 'building', hash: HASH, step: 'done' }, image };
  else {
    const check = { ok: true, messages: [] };
    st = {
      ...out,
      state: 'ready',
      build: { status: 'building', hash: HASH, step: 'done' },
      image: { ...image, check },
      finished: started + BUILD_S,
    };
    if (sys && !fw.cancelledAt && !fw.delivered) {
      fw.delivered = true;
      sys.upload = {
        kind: 'firmware',
        state: 'complete',
        size: IMAGE_SIZE,
        received: IMAGE_SIZE,
        sha256: SHA,
        check,
        source: 'asu',
      };
    }
    if (sys && sys.upload?.source !== 'asu') {
      const { image: _i, ...rest } = st;
      st = { ...rest, state: 'checked' };
    }
  }
  if (fw.cancelledAt !== undefined && st.state !== 'ready' && st.state !== 'checked')
    return { ...st, state: 'cancelled', finished: Math.floor(fw.cancelledAt / 1000) };
  return st;
}
