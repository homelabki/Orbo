import { describe, expect, it } from 'vitest';
import type { SpeedtestResult, SpeedtestSettings } from '$api';
import { speedRows } from './speedtest';

const settings = (mwan3: boolean): SpeedtestSettings => ({
  persist: false,
  db: '/etc/orbo/speedtest.json',
  download_url: '',
  upload_url: '',
  ping_host: '1.1.1.1',
  server: 'speed.cloudflare.com',
  duration: 10,
  streams: 4,
  limit_mb: 1000,
  lines: [
    { iface: 'wan', device: 'wan', primary: true },
    { iface: 'wan2', device: 'lan1', primary: false },
  ],
  mwan3,
});
const res = (iface: string, ts: number): SpeedtestResult => ({
  ts,
  iface,
  sqm: false,
  down_bps: 1e8,
  up_bps: 1e7,
  bytes: 0,
});

describe('speedRows', () => {
  it('lists every line with its newest result, in the page order', () => {
    const rows = speedRows(
      settings(true),
      [res('wan', 30), res('wan2', 20), res('wan', 10)],
      ['wan2', 'wan'],
    );
    expect(rows.map((r) => r.iface)).toEqual(['wan2', 'wan']);
    expect(rows[1]!.last?.ts).toBe(30);
    expect(rows.every((r) => r.allowed)).toBe(true);
  });

  it('allows only the main line without mwan3', () => {
    const rows = speedRows(settings(false), [], ['wan', 'wan2']);
    expect(rows.map((r) => [r.iface, r.allowed, r.last])).toEqual([
      ['wan', true, undefined],
      ['wan2', false, undefined],
    ]);
  });

  it('puts lines the page does not show last and is empty without settings', () => {
    expect(speedRows(settings(true), [], ['wan2']).map((r) => r.iface)).toEqual(['wan2', 'wan']);
    expect(speedRows(undefined, [], [])).toEqual([]);
  });
});
