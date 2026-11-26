// system (#66): the mock `orbo.system` follows router/ucode/orbo-system.uc: chunked uploads with
// offsets and limits, the image check before sysupgrade, the reboot schedule, restore from an upload.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { BACKUP_MAX, CHUNK_MAX, DEMO_BACKUP, UPLOAD_MAX, nextRun } from './system';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

const b64 = (s: string) => btoa(s);

describe('maintenance (orbo.system)', () => {
  it('reports limits and the board schedule', async () => {
    const s = unwrap(await b.maintenance.status());
    expect([s.upload_max, s.chunk_max, s.backup_max, s.upload]).toEqual([
      UPLOAD_MAX,
      CHUNK_MAX,
      BACKUP_MAX,
      null,
    ]);
    expect(s.reboot).toMatchObject({ enabled: true, day: 'sun', time: '04:00' });
    expect(s.reboot.next).toBeGreaterThan(clock.now() / 1000);
  });

  it('downloads a gzip backup named after the host', async () => {
    const r = unwrap(await b.maintenance.backup());
    expect(r.name).toMatch(/^backup-orbo-home-\d{4}-\d{2}-\d{2}\.tar\.gz$/);
    expect(r.data).toBe(DEMO_BACKUP);
    expect(atob(r.data).charCodeAt(0)).toBe(0x1f);
  });

  it('takes chunks in order and completes', async () => {
    const big = await b.maintenance.uploadStart('firmware', UPLOAD_MAX + 1);
    expect(!big.ok && big.error.fields).toEqual({ size: 'too-long' });
    unwrap(await b.maintenance.uploadStart('firmware', 6));
    const skip = await b.maintenance.uploadChunk(3, b64('abc'));
    expect(!skip.ok && skip.error.fields).toEqual({ offset: 'bad-value' });
    expect(unwrap(await b.maintenance.uploadChunk(0, b64('abc'))).received).toBe(3);
    const done = unwrap(await b.maintenance.uploadChunk(3, b64('def')));
    expect(done.state).toBe('complete');
    expect(done.sha256).toMatch(/^[0-9a-f]{64}$/);
    const more = await b.maintenance.uploadChunk(6, b64('x'));
    expect(!more.ok && more.error.kind).toBe('conflict');
  });

  it('flashes only a checked image and goes offline', async () => {
    unwrap(await b.maintenance.uploadStart('firmware', 6));
    unwrap(await b.maintenance.uploadChunk(0, b64('abcdef')));
    const early = await b.maintenance.sysupgrade({ keep: true });
    expect(!early.ok && early.error.fields).toEqual({ check: 'required' });
    const c = unwrap(await b.maintenance.firmwareCheck());
    expect(c.check?.ok).toBe(false);
    const refused = await b.maintenance.sysupgrade({ keep: true });
    expect(!refused.ok && refused.error.fields).toEqual({ check: 'rejected' });

    const size = 2 * 1024 * 1024;
    unwrap(await b.maintenance.uploadStart('firmware', size));
    const part = 'x'.repeat(36 * 1024);
    for (let off = 0; off < size; off += part.length)
      unwrap(await b.maintenance.uploadChunk(off, b64(part.slice(0, Math.min(part.length, size - off)))));
    expect(unwrap(await b.maintenance.firmwareCheck()).check).toEqual({ ok: true, messages: [] });
    expect(unwrap(await b.maintenance.sysupgrade({ keep: true })).state).toBe('flashing');
    const off = await b.maintenance.status();
    expect(!off.ok && off.error.kind).toBe('network');
  });

  it('saves the reboot schedule', async () => {
    const bad = await b.maintenance.setSchedule({ enabled: true, day: 'someday' as 'sun', time: '4' });
    expect(!bad.ok && bad.error.fields).toEqual({ day: 'bad-value', time: 'bad-value' });
    const s = unwrap(await b.maintenance.setSchedule({ enabled: false, day: 'daily', time: '03:00' }));
    expect(s).toEqual({ enabled: false, day: 'daily', time: '03:00' });
    expect(unwrap(await b.maintenance.status()).reboot.enabled).toBe(false);
  });

  it('computes the next run in local time', () => {
    const now = new Date(2026, 10, 22, 12, 20).getTime(); // Sun 22 Nov 2026
    const at = (s: number) => new Date(s * 1000);
    expect(at(nextRun({ enabled: true, day: 'sun', time: '04:00' }, now)!).getDate()).toBe(29);
    expect(at(nextRun({ enabled: true, day: 'sun', time: '13:00' }, now)!).getDate()).toBe(22);
    expect(at(nextRun({ enabled: true, day: 'daily', time: '04:00' }, now)!).getDate()).toBe(23);
    expect(nextRun({ enabled: false, day: 'sun', time: '04:00' }, now)).toBeUndefined();
  });

  it('restores an uploaded backup through the wizard, refuses non-gzip', async () => {
    const none = await b.wizard.restore({ upload: true });
    expect(!none.ok && none.error.fields).toEqual({ archive: 'required' });
    const bad = 'not a backup';
    unwrap(await b.maintenance.uploadStart('backup', bad.length));
    const r = await b.maintenance.uploadChunk(0, b64(bad));
    expect(!r.ok && r.error.fields).toEqual({ data: 'bad-value' });
    const raw = atob(DEMO_BACKUP);
    unwrap(await b.maintenance.uploadStart('backup', raw.length));
    unwrap(await b.maintenance.uploadChunk(0, DEMO_BACKUP));
    const restored = unwrap(await b.wizard.restore({ upload: true }));
    expect(restored.status.state).toBe('staged');
  });
});
