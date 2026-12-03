// apps (#78): the demo's per-app traffic, mirroring router/ucode/orbo-apps.uc. netifyd is installed
// and on in the demo home. Today's bytes grow with the time of day (a full day of the table below by
// midnight); the six days before vary a little around it. Devices are the demo's (fixtures/clients).
import type { AppCategory, AppDay, AppsStatus, AppUsage } from '../api/types';
import { noise } from './clock';
import { CLIENTS } from './fixtures/clients';

const GB = 1e9;
const MB = 1e6;
const MINUTE = 60_000;
const DAY_MS = 86_400_000;

export interface MockApps {
  /** Absent = the demo home's choice: on. */
  enabled?: boolean;
  /** Turned on in this demo (ms): counting starts again then. */
  onAt?: number;
  /** Turned off (ms): today's counters stop there. */
  offAt?: number;
  /** `reset` (ms): today and the history start empty then. */
  resetAt?: number;
}

const mac = (name: string) => CLIENTS.find((c) => c.name === name)!.mac;

interface DemoApp {
  id: string;
  name: string;
  category?: AppCategory;
  /** Bytes over a whole day: [device, download, upload]. */
  devices: [string, number, number][];
}

// prettier-ignore
export const APPS: DemoApp[] = [
  { id: 'netify.netflix', name: 'Netflix', category: 'video', devices: [['Living-room TV', 9.8 * GB, 120 * MB], ['Apple TV', 0.9 * GB, 12 * MB], ['Kids iPad', 0.6 * GB, 9 * MB]] },
  { id: 'netify.youtube', name: 'YouTube', category: 'video', devices: [['Living-room TV', 5.1 * GB, 70 * MB], ['Kids iPad', 2.9 * GB, 40 * MB], ['Pixel 8', 0.8 * GB, 14 * MB], ['Kids laptop', 0.5 * GB, 8 * MB]] },
  { id: 'netify.zoom', name: 'Zoom', category: 'calls', devices: [['Work laptop', 2.1 * GB, 1.4 * GB], ['MacBook Air', 0.3 * GB, 0.2 * GB]] },
  { id: 'netify.steam', name: 'Steam', category: 'gaming', devices: [['Desk PC', 3.4 * GB, 40 * MB], ['Game console', 0.2 * GB, 6 * MB]] },
  { id: 'netify.icloud', name: 'iCloud', category: 'cloud', devices: [['Work laptop', 0.6 * GB, 1.1 * GB], ["Sam's iPhone", 0.3 * GB, 0.4 * GB], ['MacBook Air', 0.2 * GB, 0.3 * GB], ['Kids iPad', 0.1 * GB, 0.2 * GB]] },
  { id: 'netify.xbox-live', name: 'Xbox Live', category: 'gaming', devices: [['Game console', 1.6 * GB, 0.3 * GB]] },
  { id: 'netify.tiktok', name: 'TikTok', category: 'social', devices: [["Sam's iPhone", 0.9 * GB, 30 * MB], ['Kids iPad', 0.6 * GB, 20 * MB], ['Guest phone', 0.2 * GB, 8 * MB]] },
  { id: 'netify.spotify', name: 'Spotify', category: 'music', devices: [['Pixel 8', 0.4 * GB, 6 * MB], ['Sonos kitchen', 0.35 * GB, 4 * MB], ['MacBook Air', 0.15 * GB, 2 * MB]] },
  { id: 'netify.whatsapp', name: 'WhatsApp', category: 'messaging', devices: [['Pixel 8', 0.25 * GB, 0.12 * GB], ["Sam's iPhone", 0.2 * GB, 0.1 * GB], ['Guest phone', 0.05 * GB, 0.02 * GB]] },
  { id: 'netify.teams', name: 'Microsoft Teams', category: 'calls', devices: [['Work laptop', 0.4 * GB, 0.25 * GB]] },
  { id: 'netify.instagram', name: 'Instagram', category: 'social', devices: [['Pixel 8', 0.3 * GB, 20 * MB], ["Sam's iPhone", 0.2 * GB, 15 * MB]] },
  { id: 'netify.synology', name: 'Synology', devices: [['NAS', 0.1 * GB, 0.4 * GB]] },
  { id: 'netify.ring', name: 'Ring', devices: [['Doorbell camera', 5 * MB, 45 * MB]] },
  { id: 'unknown', name: 'Unknown', devices: [['NAS', 0.15 * GB, 0.2 * GB], ['Desk PC', 0.1 * GB, 30 * MB], ['ESP-3F2A', 1 * MB, 2 * MB], ['Smart-home hub', 20 * MB, 15 * MB]] },
];

function midnight(t: number): number {
  const d = new Date(t);
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}

function dayKey(t: number): string {
  const d = new Date(t);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

const total = (a: { rx: number; tx: number }) => a.rx + a.tx;
const byTotal = <T extends { rx: number; tx: number }>(a: T, b: T) => total(b) - total(a);

export function status(st: MockApps, installed: boolean, t: number, seed: number): AppsStatus {
  if (!installed)
    return { installed: false, enabled: false, running: false, local_only: false, apps: [], days: [] };
  const enabled = st.enabled ?? true;
  const today = midnight(t);
  const start = Math.max(today, st.onAt ?? 0, st.resetAt ?? 0);
  const end = enabled ? t : Math.min(t, st.offAt ?? t);
  // The collector's first run comes a minute after netifyd's first export. At midnight it is
  // already running, so today counts from the start (at least a minute's worth).
  const counted = start === today || end - start >= MINUTE;
  const share = counted
    ? Math.min(1, Math.max(MINUTE, Math.floor(end / MINUTE) * MINUTE - start) / DAY_MS)
    : 0;

  const apps: AppUsage[] = counted
    ? APPS.map((a) => {
        const devices = a.devices
          .map(([name, rx, tx]) => ({
            mac: mac(name),
            rx: Math.round(rx * share),
            tx: Math.round(tx * share),
          }))
          .sort(byTotal);
        const rx = devices.reduce((s, d) => s + d.rx, 0);
        const tx = devices.reduce((s, d) => s + d.tx, 0);
        return { id: a.id, name: a.name, ...(a.category ? { category: a.category } : {}), rx, tx, devices };
      }).sort(byTotal)
    : [];

  const days: AppDay[] = [];
  for (let i = 6; i >= 1; i--) {
    const d = midnight(today - i * DAY_MS + DAY_MS / 2);
    if (st.resetAt !== undefined && d < midnight(st.resetAt)) continue;
    const list = APPS.map((a) => {
      const f = 0.75 + noise(`apps:${a.id}`, seed, Math.floor(d / DAY_MS)) * 0.5;
      return {
        id: a.id,
        name: a.name,
        rx: Math.round(a.devices.reduce((s, x) => s + x[1], 0) * f),
        tx: Math.round(a.devices.reduce((s, x) => s + x[2], 0) * f),
      };
    }).sort(byTotal);
    days.push({ day: dayKey(d), apps: list });
  }
  days.push({ day: dayKey(today), apps: apps.map(({ id, name, rx, tx }) => ({ id, name, rx, tx })) });

  return {
    installed: true,
    enabled,
    running: enabled,
    local_only: true,
    since: Math.floor(start / 1000),
    ...(counted ? { updated: Math.floor(end / MINUTE) * 60 } : {}),
    apps,
    days,
  };
}

/** `setEnabled`: off freezes today's counters, on counts again from now. */
export function setEnabled(st: MockApps, on: boolean, t: number): void {
  const was = st.enabled ?? true;
  if (on === was) return;
  st.enabled = on;
  if (on) {
    st.onAt = t;
    delete st.offAt;
  } else st.offAt = t;
}
