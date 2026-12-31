// Logs & events (#62): event kinds and day groups, logd lines parsed and filtered, the bounded log
// buffer at 10 000 lines, the windowed rendering, and the page on the mock backend.
import { cleanup, fireEvent, render, screen } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ok, unwrap, type LogEntry, type RouterEvent } from '$api';
import { backend, resetDemo } from '../../mock/backend';
import { badgeOf, byDay, filterLines, kindOf, merge, services, stamp, toLine, windowOf } from './model';

const ev = (over: Partial<RouterEvent>): RouterEvent => ({
  id: 'r1',
  ts: 1795350000,
  type: 'dhcp',
  severity: 'info',
  key: 'events.dhcp.lease',
  params: {},
  ...over,
});
const entry = (id: number, msg: string, priority = 30): LogEntry => ({
  id,
  time: id * 1000,
  priority,
  source: 'syslog',
  msg,
});

describe('events', () => {
  it('kinds and badges', () => {
    expect(kindOf(ev({ type: 'wan-failover' }))).toBe('internet');
    expect(kindOf(ev({ type: 'firewall-block' }))).toBe('security');
    expect(badgeOf(ev({ type: 'apply', key: 'events.apply.kept' }))).toBe('logs.badge.kept');
    expect(badgeOf(ev({ type: 'apply', key: 'events.apply.kept.labels' }))).toBe('logs.badge.kept');
    expect(badgeOf(ev({ type: 'apply', key: 'events.apply.rolled-back.one' }))).toBe('logs.badge.rolledBack');
    expect(badgeOf(ev({ type: 'wan-failover', key: 'events.wan.offline' }))).toBe('logs.badge.failover');
  });

  it('groups by local day, newest first', () => {
    const a = new Date(2026, 10, 22, 9, 0).getTime() / 1000;
    const b = new Date(2026, 10, 22, 13, 0).getTime() / 1000;
    const c = new Date(2026, 10, 21, 21, 0).getTime() / 1000;
    const d = byDay([ev({ id: 'a', ts: a }), ev({ id: 'c', ts: c }), ev({ id: 'b', ts: b })]);
    expect(d.map((x) => x.events.map((e) => e.id))).toEqual([['b', 'a'], ['c']]);
  });
});

describe('system log', () => {
  it('parses priority and service', () => {
    const l = toLine(entry(1, 'dnsmasq[1873]: DHCPACK(br-lan) 192.168.1.61', 3 * 8 + 6));
    expect([l.tag, l.service]).toEqual(['daemon.info', 'dnsmasq']);
    expect(toLine(entry(2, 'kernel: [1.2] drop wan in', 4)).tag).toBe('kern.warn');
    expect(stamp(new Date(2026, 10, 22, 13, 40, 2).getTime())).toBe('Sun Nov 22 13:40:02 2026');
  });

  it('filters by text, level and service', () => {
    const lines = [
      toLine(entry(1, 'dnsmasq[1]: a 192.168.1.61', 30)),
      toLine(entry(2, 'hostapd: b', 28)),
      toLine(entry(3, 'https-dns-proxy[2]: timed out', 27)),
    ];
    expect(filterLines(lines, '192.168', 'all', 'all').map((l) => l.id)).toEqual([1]);
    expect(filterLines(lines, '', 'warn', 'all').map((l) => l.id)).toEqual([2, 3]);
    expect(filterLines(lines, '', 'err', 'all').map((l) => l.id)).toEqual([3]);
    expect(filterLines(lines, '', 'all', 'hostapd').map((l) => l.id)).toEqual([2]);
    expect(services(lines)).toEqual(['dnsmasq', 'hostapd', 'https-dns-proxy']);
  });

  it('merges polls by id, keeps 10 000 lines, restarts with logd', () => {
    let buf = merge(
      [],
      Array.from({ length: 9_990 }, (_, i) => entry(i, `x ${i}`)),
    );
    buf = merge(
      buf,
      Array.from({ length: 300 }, (_, i) => entry(9_800 + i, `x ${9_800 + i}`)),
    );
    expect(buf).toHaveLength(10_000);
    expect(buf.at(-1)!.id).toBe(10_099);
    expect(buf[0]!.id).toBe(100);
    expect(merge(buf, [entry(1, 'after reboot')]).map((l) => l.id)).toEqual([1]);
  });

  it('renders only the rows on screen', () => {
    expect(windowOf(10_000, 0, 440, 20)).toEqual({ from: 0, to: 32 });
    expect(windowOf(10_000, 199_560, 440, 20)).toEqual({ from: 9968, to: 10_000 });
  });

  it('the mock ring has the board size and grows with time', async () => {
    resetDemo();
    unwrap(await backend.session.login('root', 'demo'));
    const all = unwrap(await backend.logs.read());
    expect(all).toHaveLength(1862);
    expect(unwrap(await backend.logs.read(50))).toHaveLength(50);
  });
});

describe('Logs page', () => {
  beforeEach(async () => {
    resetDemo();
    await backend.session.login('root', 'demo');
  });
  afterEach(() => {
    cleanup();
    document.body.innerHTML = '';
  });

  it('shows events, filters them, and opens the system log', async () => {
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByRole('heading', { name: /events? today/ })).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Security' }));
    expect(screen.getByRole('button', { name: 'Security' }).getAttribute('aria-pressed')).toBe('true');
    await fireEvent.click(screen.getByRole('radio', { name: 'System log' }));
    const log = await screen.findByRole('log');
    // The demo log grows with time: a slow machine may see a line or two arrive.
    expect(log.getAttribute('aria-label')).toMatch(/System log, 186[2-9] lines/);
    // Windowed: far fewer rows in the DOM than lines.
    expect(log.querySelectorAll('.line').length).toBeLessThan(100);
  });

  // #333: the demo's "today" holds today's events right after midnight and just before it.
  for (const [h, m] of [
    [0, 2],
    [23, 59],
  ] as const)
    it(`shows today's events at ${h}:${String(m).padStart(2, '0')}`, async () => {
      vi.useFakeTimers({ toFake: ['Date'] });
      vi.setSystemTime(new Date(2026, 11, 6, h, m, 30));
      try {
        resetDemo();
        await backend.session.login('root', 'demo');
        const { default: Page } = await import('./Page.svelte');
        render(Page);
        expect(await screen.findByRole('heading', { name: /^9 events today/ })).toBeTruthy();
        expect(screen.getByRole('region', { name: /^Today,/ })).toBeTruthy();
        expect(screen.getByRole('region', { name: /^Yesterday,/ })).toBeTruthy();
      } finally {
        vi.useRealTimers();
      }
    });

  it('hides an unused uplink going down and names uplinks by use (#217)', async () => {
    const now = Math.floor(Date.now() / 1000);
    const e = (id: string, iface: string, key: string): RouterEvent => ({
      id,
      ts: now,
      type: 'interface',
      severity: 'warning',
      key,
      params: { iface },
      iface,
    });
    vi.spyOn(backend.wan, 'status').mockResolvedValue(
      ok({
        uplinks: [
          { interface: 'wan', proto: 'dhcp', up: false, dns: [], mwan3: 'disabled' },
          { interface: 'wwan', proto: 'dhcp', up: true, dns: [], mwan3: 'online' },
        ],
        modems: [],
      }),
    );
    vi.spyOn(backend.events, 'list').mockResolvedValue(
      ok({
        events: [
          e('r1', 'wan', 'events.iface.down'),
          e('r2', 'wan6', 'events.iface.down'),
          e('r3', 'wwan', 'events.iface.up'),
        ],
        more: false,
      }),
    );
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByText('Wi-Fi uplink is connected.')).toBeTruthy();
    expect(screen.queryByText(/disconnected/)).toBeNull();
    expect(screen.getByRole('heading', { name: /^1 event today/ })).toBeTruthy();
    vi.restoreAllMocks();
  });
});
