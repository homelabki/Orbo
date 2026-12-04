// firmware (#252): the mock online upgrade follows the router's contract: a check makes the plan,
// a build goes queued → building → downloading → verifying → ready and leaves a checked image in
// the upload slot (source "asu") that maintenance.sysupgrade flashes; one run at a time; cancel.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { BUILD_S, CHECK_S, TARGET_VERSION } from './firmware';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

const wait = (s: number) => clock.advance(s * 1000);

describe('firmware', () => {
  it('starts idle with the running firmware', async () => {
    const s = unwrap(await b.firmware.status());
    expect(s.state).toBe('idle');
    expect(s.current).toEqual({
      version: '25.12.0',
      revision: 'r29456-4a1c2e5f0b',
      target: 'mediatek/filogic',
      board: 'orbo,demo-ax3000',
    });
    expect(s.ram_max).toBeGreaterThan(0);
  });

  it('check makes the plan: Orbo reinstalled, its dependencies built in', async () => {
    expect(unwrap(await b.firmware.check()).state).toBe('checking');
    expect((await b.firmware.check()).ok).toBe(false);
    wait(CHECK_S);
    const s = unwrap(await b.firmware.status());
    expect(s.state).toBe('checked');
    expect(s.plan).toMatchObject({
      version: TARGET_VERSION,
      profile: 'orbo_demo-ax3000',
      reinstall: ['orbo', 'orbo-tailscale'],
    });
    expect(s.plan!.packages).toContain('uhttpd-mod-ubus');
    expect(s.plan!.packages).not.toContain('orbo');
    expect(s.plan!.added.length).toBeLessThan(s.plan!.packages.length);
  });

  it('build: queue, build, download, ready; the image is installed like an upload', async () => {
    expect((await b.firmware.build('')).ok).toBe(false);
    unwrap(await b.firmware.build(TARGET_VERSION));
    wait(3);
    let s = unwrap(await b.firmware.status());
    expect([s.state, s.build?.status, s.build?.queue]).toEqual(['building', 'queued', 2]);
    wait(6);
    expect(unwrap(await b.firmware.status()).build?.status).toBe('building');
    wait(5);
    s = unwrap(await b.firmware.status());
    expect(s.state).toBe('downloading');
    expect(s.progress!.received).toBeLessThan(s.progress!.total);
    wait(BUILD_S);
    s = unwrap(await b.firmware.status());
    expect(s.state).toBe('ready');
    expect(s.image?.check).toEqual({ ok: true, messages: [] });

    const up = unwrap(await b.maintenance.status()).upload;
    expect(up).toMatchObject({ kind: 'firmware', state: 'complete', source: 'asu', sha256: s.image!.sha256 });
    expect(unwrap(await b.maintenance.sysupgrade({ keep: true })).state).toBe('flashing');
  });

  it('cancel stops a build; afterwards it forgets the image', async () => {
    unwrap(await b.firmware.build(TARGET_VERSION));
    wait(4);
    expect(unwrap(await b.firmware.cancel()).state).toBe('cancelled');
    wait(BUILD_S);
    expect(unwrap(await b.firmware.status()).state).toBe('cancelled');
    expect(unwrap(await b.maintenance.status()).upload).toBeNull();

    unwrap(await b.firmware.build(TARGET_VERSION));
    wait(BUILD_S);
    expect(unwrap(await b.firmware.status()).state).toBe('ready');
    expect(unwrap(await b.firmware.cancel()).state).toBe('idle');
    expect(unwrap(await b.maintenance.status()).upload).toBeNull();
  });

  it('an unknown version fails like the router', async () => {
    expect((await b.firmware.check("1'")).ok).toBe(false);
    unwrap(await b.firmware.check('24.10.8'));
    wait(CHECK_S);
    const s = unwrap(await b.firmware.status());
    expect([s.state, s.error?.code]).toEqual(['failed', 'no-version']);
  });
});
