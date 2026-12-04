// install space (#251): the Space for apps card's model, and the demo's orbo.storage space methods.
import { beforeEach, describe, expect, it } from 'vitest';
import type { StorageDrive, StorageSpace } from '$api';
import { unwrap } from '../../api/errors';
import { createMockBackend, INSTALL_MS, type MockBackend } from '../../mock/backend';
import { manualClock, type ManualClock } from '../../mock/clock';
import { JOB_MS, LEB } from '../../mock/space';
import {
  eligibleDrives,
  flashNotes,
  jobFailed,
  overlayPct,
  partStatus,
  times,
  unusedOrboVolume,
} from './space';

const MiB = 1024 * 1024;

function space(o: Partial<StorageSpace> = {}): StorageSpace {
  return {
    overlay: { device: '/dev/ubi0_2', fs: 'ubifs', size: 32 * MiB, free: 8 * MiB, extroot: false },
    extroot: { state: 'off', revertable: false },
    flash: { parts: [], ubi: [], verdict: 'none', notes: [], offer: null },
    job: null,
    ...o,
  };
}

const drive = (device: string, size: number): StorageDrive => ({ device, size, mount: null, usb: true });

describe('space model', () => {
  it('drives that may hold the space: big enough, bigger than the overlay, not the overlay', () => {
    const d = [
      drive('/dev/sda1', 16 * 1024 * MiB),
      drive('/dev/sdb1', 48 * MiB),
      drive('/dev/sdc1', 30 * MiB),
    ];
    expect(eligibleDrives(d, space()).map((x) => x.device)).toEqual(['/dev/sda1']);
    expect(eligibleDrives(d, space({ overlay: null }))).toEqual([]);
    expect(eligibleDrives(d, undefined)).toEqual([]);
  });

  it('usage, notes in a stable order, partition status, ratio, failed jobs', () => {
    expect(overlayPct(space())).toBe(75);
    expect(overlayPct(space({ overlay: null }))).toBe(0);
    const s = space({
      flash: { parts: [], ubi: [], verdict: 'info', notes: ['ubi-full', 'backup-firmware'], offer: null },
    });
    expect(flashNotes(s)).toEqual(['ubi-full', 'backup-firmware']);
    expect(
      partStatus({ index: 9, name: 'rootfs', size: 1, role: 'firmware', ubi: 'ubi0', in_use: true }),
    ).toBe('attached');
    expect(partStatus({ index: 0, name: '0:SBL1', size: 1, role: 'boot', in_use: true })).toBe('used');
    expect(
      partStatus({ index: 10, name: 'rootfs_1', size: 1, role: 'backup', ubi_image: true, in_use: false }),
    ).toBe('image');
    expect(partStatus({ index: 12, name: 'reserved', size: 1, role: 'vendor', in_use: false })).toBe(
      'unused',
    );
    expect(times(150 * MiB, space())).toBe(4);
    expect(times(10, space())).toBe(1);
    expect(
      jobFailed(
        space({ job: { kind: 'drive', device: '/dev/sda1', state: 'failed', step: 'format', at: 1 } }),
      ),
    ).toBe(true);
    expect(
      unusedOrboVolume(
        space({
          flash: {
            parts: [],
            ubi: [
              {
                device: 'ubi0',
                mtd: 9,
                size: 1,
                free: 1,
                leb_size: 1,
                overlay: true,
                volumes: [{ id: 3, name: 'orbo_extra', size: 5, role: 'orbo', in_use: false }],
              },
            ],
            verdict: 'none',
            notes: [],
            offer: null,
          },
        }),
      ),
    ).toEqual({ ubi: 'ubi0', size: 5 });
  });
});

describe('demo orbo.storage space (#251)', () => {
  let clock: ManualClock;
  let b: MockBackend;

  beforeEach(async () => {
    clock = manualClock();
    b = createMockBackend({ clock });
    unwrap(await b.session.login('root', 'demo'));
  });

  async function install(id: 'extroot' | 'ubi') {
    const j = unwrap(await b.features.install(id));
    clock.advance(INSTALL_MS + 1);
    expect(unwrap(await b.features.job(j.id)).state).toBe('done');
  }

  async function restart() {
    unwrap(await b.system.reboot());
    clock.advance(61_000);
    unwrap(await b.session.login('root', 'demo'));
  }

  it('reports the flash: a backup slot left alone and an offer of free LEBs', async () => {
    const s = unwrap(await b.storage.space());
    expect(s.overlay).toMatchObject({ device: '/dev/ubi0_2', fs: 'ubifs', extroot: false });
    expect(s.extroot).toEqual({ state: 'off', revertable: false, blocked: 'no-mkfs' });
    expect(s.flash.verdict).toBe('action');
    expect(s.flash.notes).toEqual(['backup-firmware']);
    expect(s.flash.offer).toEqual({ ubi: 'ubi0', size: 1207 * LEB, reuse: false });
    expect(s.flash.needs).toBe('ubi');
    expect(s.flash.parts.find((p) => p.name === 'rootfs_1')).toMatchObject({ role: 'backup', in_use: false });
    expect(s.flash.parts.filter((p) => p.role === 'boot').every((p) => p.in_use)).toBe(true);
  });

  it('a drive: refused without mkfs and without confirm, then pending, active after a restart, and back', async () => {
    let r = await b.storage.useDrive('/dev/sda1', '/dev/sda1');
    expect(!r.ok && r.error.fields).toEqual({ package: 'e2fsprogs' });
    await install('extroot');
    r = await b.storage.useDrive('/dev/sda1', '');
    expect(!r.ok && r.error.fields).toEqual({ confirm: 'required' });
    let s = unwrap(await b.storage.useDrive('/dev/sda1', '/dev/sda1'));
    expect(s.job).toMatchObject({ kind: 'drive', state: 'running' });
    r = await b.storage.useFlash(s.flash.offer!.size);
    expect(!r.ok && r.error.fields).toEqual({ job: 'running' });
    clock.advance(JOB_MS + 1);
    s = unwrap(await b.storage.space());
    expect(s.job?.state).toBe('done');
    expect(s.extroot).toMatchObject({
      state: 'pending',
      kind: 'drive',
      device: '/dev/sda1',
      revertable: true,
    });
    expect(s.flash.offer).toBeNull();
    // Formatted: the Photos drive is an empty ext4 drive now.
    expect(unwrap(await b.storage.status()).drives[0]).toMatchObject({ label: 'orbo-extroot', fs: 'ext4' });

    await restart();
    s = unwrap(await b.storage.space());
    expect(s.extroot.state).toBe('active');
    expect(s.overlay).toMatchObject({ device: '/dev/sda1', fs: 'ext4', extroot: true });
    expect(s.overlay!.size).toBeGreaterThan(60e9);
    expect(s.job).toBeNull();
    expect(unwrap(await b.storage.status()).drives).toEqual([]);

    s = unwrap(await b.storage.stopExtra());
    expect(s.extroot.state).toBe('stopping');
    await restart();
    s = unwrap(await b.storage.space());
    expect(s.extroot.state).toBe('off');
    expect(s.overlay).toMatchObject({ device: '/dev/ubi0_2', extroot: false });
  });

  it('free flash: the size must match, the volume stays after stopping and can be freed', async () => {
    let s = unwrap(await b.storage.space());
    const size = s.flash.offer!.size;
    let r = await b.storage.useFlash(size);
    expect(!r.ok && r.error.fields).toEqual({ package: 'ubi-utils' });
    await install('ubi');
    r = await b.storage.useFlash(size - LEB);
    expect(!r.ok && r.error.fields).toEqual({ size: 'changed' });
    unwrap(await b.storage.useFlash(size));
    clock.advance(JOB_MS + 1);
    s = unwrap(await b.storage.space());
    expect(s.extroot).toMatchObject({ state: 'pending', kind: 'flash' });
    // Cancel before the restart: off again, Orbo's volume left unused.
    s = unwrap(await b.storage.stopExtra());
    expect(s.extroot.state).toBe('off');
    expect(s.flash.offer).toEqual({ ubi: 'ubi0', size, reuse: true });
    expect(unusedOrboVolume(s)).toEqual({ ubi: 'ubi0', size });
    s = unwrap(await b.storage.removeVolume());
    expect(unusedOrboVolume(s)).toBeNull();
    expect(s.flash.offer).toEqual({ ubi: 'ubi0', size, reuse: false });
  });
});
