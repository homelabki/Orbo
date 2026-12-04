// install space (#251): the demo's `orbo.storage space` and its jobs, following
// router/ucode/orbo-storage.uc and router/libexec/orbo-space. The demo router has Qualcomm-style NAND:
// boot loader and ART partitions, the firmware's UBI device `ubi0` (rootfs_data = the 32 MiB overlay)
// with free LEBs, and an unused backup firmware slot `rootfs_1`. So both ways are offered: the Photos
// drive and a new `orbo_extra` volume. A job takes JOB_MS; a restart makes it active.
import { err, ok, type Result } from '../api/errors';
import type { FlashPart, FlashReport, FlashUbi, SpaceJob, StorageDrive, StorageSpace } from '../api/types';

const MiB = 1024 * 1024;
export const LEB = 126_976;
/** How long a demo job runs, ms. */
export const JOB_MS = 4000;

/** What survives a reload. `bootAt`: the boot the change was made in (pending until the next one). */
export interface MockSpace {
  setup?: { kind: 'drive' | 'flash'; device: string; uuid: string; size: number; bootAt: number };
  /** Turned off while active: in use until the next restart. */
  stopAt?: number;
  /** The drive Orbo formatted (ext4 `orbo-extroot`). */
  formatted?: string;
  /** Orbo's `orbo_extra` volume exists (LEBs). */
  volume?: number;
  job?: { kind: 'drive' | 'flash'; device: string; size?: number; startedAt: number; applied?: boolean };
}

export interface SpaceCtx {
  installed: Record<string, boolean>;
  /** The current boot (`bootAt` of the backend). */
  bootAt: number;
  /** The flash overlay (orbo.packages status). */
  flash: { total: number; used: number; free: number };
  drives: StorageDrive[];
}

const p = (
  index: number,
  name: string,
  size: number,
  role: FlashPart['role'],
  extra?: Partial<FlashPart>,
): FlashPart => ({
  index,
  name,
  size,
  role,
  in_use: role === 'boot' || role === 'calibration',
  ...extra,
});

export const DEMO_PARTS: FlashPart[] = [
  p(0, '0:SBL1', 1 * MiB, 'boot'),
  p(1, '0:MIBIB', 1 * MiB, 'boot'),
  p(2, '0:QSEE', 3 * MiB, 'boot'),
  p(3, '0:DEVCFG', MiB / 2, 'boot'),
  p(4, '0:RPM', MiB / 2, 'boot'),
  p(5, '0:CDT', MiB / 2, 'boot'),
  p(6, '0:APPSBLENV', MiB / 2, 'boot'),
  p(7, '0:APPSBL', 1 * MiB, 'boot'),
  p(8, '0:ART', MiB / 2, 'calibration'),
  p(9, 'rootfs', 256 * MiB, 'firmware', { ubi: 'ubi0', in_use: true }),
  p(10, 'rootfs_1', 256 * MiB, 'backup', { ubi_image: true }),
];

const TOTAL_LEBS = 2000;
const SYSTEM_LEBS = { kernel: 48, rootfs: 168, rootfs_data: 272 };
const BAD_RESERVE = 40;
const RESERVE = 32 * MiB;

function freeLebs(st: MockSpace): number {
  return (
    TOTAL_LEBS -
    BAD_RESERVE -
    SYSTEM_LEBS.kernel -
    SYSTEM_LEBS.rootfs -
    SYSTEM_LEBS.rootfs_data -
    (st.volume ?? 0)
  );
}

/** The extroot state, as orbo-storage.uc reads it from fstab and /proc/mounts. */
function extroot(st: MockSpace, c: SpaceCtx): StorageSpace['extroot'] {
  const s = st.setup;
  if (!s) return { state: 'off', revertable: false, ...blocked(c) };
  const base = { kind: s.kind, device: s.device, uuid: s.uuid };
  if (st.stopAt !== undefined) return { state: 'stopping', ...base, revertable: false };
  if (s.bootAt === c.bootAt) return { state: 'pending', ...base, revertable: true };
  return { state: 'active', ...base, revertable: true };
}

function blocked(c: SpaceCtx): { blocked?: 'no-block' | 'no-mkfs' } {
  if (!c.installed.storage && !c.installed.extroot && !c.installed.ubi) return { blocked: 'no-block' };
  if (!c.installed.extroot) return { blocked: 'no-mkfs' };
  return {};
}

function flash(st: MockSpace, c: SpaceCtx, ex: StorageSpace['extroot']): FlashReport {
  const active = ex.state === 'active' || ex.state === 'stopping';
  const onFlash = active && st.setup?.kind === 'flash';
  const volumes: FlashUbi['volumes'] = [
    { id: 0, name: 'kernel', size: SYSTEM_LEBS.kernel * LEB, role: 'system', in_use: true },
    { id: 1, name: 'rootfs', size: SYSTEM_LEBS.rootfs * LEB, role: 'system', in_use: true },
    { id: 2, name: 'rootfs_data', size: SYSTEM_LEBS.rootfs_data * LEB, role: 'system', in_use: true },
  ];
  if (st.volume)
    volumes.push({ id: 3, name: 'orbo_extra', size: st.volume * LEB, role: 'orbo', in_use: onFlash });
  const ubi: FlashUbi = {
    device: 'ubi0',
    mtd: 9,
    size: TOTAL_LEBS * LEB,
    free: freeLebs(st) * LEB,
    leb_size: LEB,
    overlay: !active || onFlash,
    volumes,
  };
  const out: FlashReport = {
    parts: DEMO_PARTS,
    ubi: [ubi],
    verdict: 'info',
    notes: ['backup-firmware'],
    offer: null,
  };
  if (ex.state !== 'off') {
    out.notes.push('extroot');
    return out;
  }
  const reuse = !!st.volume;
  const free = freeLebs(st) * LEB + (st.volume ?? 0) * LEB;
  const lebs = Math.floor((free - RESERVE) / LEB);
  out.verdict = 'action';
  out.offer = { ubi: 'ubi0', size: lebs * LEB, reuse };
  if (!c.installed.ubi) out.needs = 'ubi';
  return out;
}

/** Advance a running job; at its end the fstab is written (setup). */
function tick(st: MockSpace, c: SpaceCtx, t: number): SpaceJob | null {
  const j = st.job;
  if (!j) return null;
  const f = Math.min(1, (t - j.startedAt) / JOB_MS);
  const steps: SpaceJob['step'][] =
    j.kind === 'drive'
      ? ['prepare', 'format', 'config', 'copy']
      : ['prepare', 'volume', 'format', 'config', 'copy'];
  if (f >= 1 && !j.applied) {
    j.applied = true;
    if (j.kind === 'flash') st.volume = Math.round((j.size ?? 0) / LEB);
    else st.formatted = j.device;
    st.setup = {
      kind: j.kind,
      device: j.device,
      uuid:
        j.kind === 'drive' ? 'e7f1c2a4-0b5d-4c3e-9a61-2f8d7b3c1e90' : '3c9a1f6e-7d24-4b8a-b5e0-61f2c8d94a17',
      size: j.kind === 'drive' ? (c.drives.find((d) => d.device === j.device)?.size ?? 0) : (j.size ?? 0),
      bootAt: c.bootAt,
    };
  }
  const out: SpaceJob = {
    kind: j.kind,
    device: j.device,
    state: f >= 1 ? 'done' : 'running',
    step: f >= 1 ? 'done' : steps[Math.min(steps.length - 1, Math.floor(f * steps.length))]!,
    at: Math.floor(t / 1000),
  };
  if (j.size !== undefined) out.size = j.size;
  return out;
}

export function space(st: MockSpace, c: SpaceCtx, t: number): StorageSpace {
  // A restart ends "stopping": the flash overlay is used again, as it was.
  if (st.stopAt !== undefined && st.stopAt !== c.bootAt) {
    delete st.setup;
    delete st.stopAt;
    delete st.job;
  }
  // /tmp/orbo/space does not survive a restart.
  if (st.job?.applied && st.setup && st.setup.bootAt !== c.bootAt) delete st.job;
  const job = tick(st, c, t);
  const ex = extroot(st, c);
  const active = ex.state === 'active' || ex.state === 'stopping';
  const size = active ? (st.setup?.size ?? 0) : c.flash.total;
  const used = c.flash.used;
  return {
    overlay: {
      device: active ? (st.setup?.kind === 'drive' ? st.setup.device : '/dev/ubi0_3') : '/dev/ubi0_2',
      fs: active && st.setup?.kind === 'drive' ? 'ext4' : 'ubifs',
      size,
      free: Math.max(0, size - used),
      extroot: active,
    },
    extroot: ex,
    flash: flash(st, c, ex),
    job,
  };
}

const running = (st: MockSpace, c: SpaceCtx, t: number) => tick(st, c, t)?.state === 'running';

function jobIssue(st: MockSpace, c: SpaceCtx, t: number, call: string): Result<never> | null {
  if (running(st, c, t))
    return err('conflict', 'a job is running', { call, code: 9, fields: { job: 'running' } });
  const ex = extroot(st, c);
  if (ex.state !== 'off')
    return err('conflict', 'extra install space is already set up', {
      call,
      code: 9,
      fields: { extroot: ex.state },
    });
  return null;
}

export function useDrive(
  st: MockSpace,
  c: SpaceCtx,
  device: string,
  confirm: string,
  t: number,
  call: string,
): Result<StorageSpace> {
  if (!device)
    return err('invalid', 'device must be a drive from status', { call, fields: { device: 'required' } });
  if (!/^\/dev\/[A-Za-z0-9]{1,32}$/.test(device))
    return err('invalid', 'device must be a drive from status', { call, fields: { device: 'bad-value' } });
  if (confirm !== device)
    return err('invalid', 'confirm must repeat the device', { call, fields: { confirm: 'required' } });
  const issue = jobIssue(st, c, t, call);
  if (issue) return issue;
  if (!c.installed.storage)
    return err('not-found', 'block-mount is not installed', {
      call,
      code: 4,
      fields: { package: 'block-mount' },
    });
  if (!c.installed.extroot)
    return err('not-found', 'mkfs.ext4 is not installed', {
      call,
      code: 4,
      fields: { package: 'e2fsprogs' },
    });
  const d = c.drives.find((x) => x.device === device);
  if (!d)
    return err('not-found', `${device} is not a drive`, { call, code: 4, fields: { device: 'not-found' } });
  if ((d.size ?? 0) < 64 * MiB)
    return err('invalid', `${device} cannot hold the install space`, {
      call,
      fields: { device: 'too-small' },
    });
  st.job = { kind: 'drive', device, startedAt: t };
  return ok(space(st, c, t));
}

export function useFlash(
  st: MockSpace,
  c: SpaceCtx,
  size: number,
  t: number,
  call: string,
): Result<StorageSpace> {
  const issue = jobIssue(st, c, t, call);
  if (issue) return issue;
  const o = space(st, c, t).flash.offer;
  if (!o)
    return err('conflict', 'no unused flash Orbo can use', { call, code: 9, fields: { flash: 'none' } });
  if (size !== o.size)
    return err('conflict', 'the flash changed: read space again', {
      call,
      code: 9,
      fields: { size: 'changed' },
    });
  if (!c.installed.ubi)
    return err('not-found', 'ubi-utils is not installed', {
      call,
      code: 4,
      fields: { package: 'ubi-utils' },
    });
  if (o.reuse) delete st.volume;
  st.job = { kind: 'flash', device: 'ubi0:orbo_extra', size, startedAt: t };
  return ok(space(st, c, t));
}

export function stopExtra(st: MockSpace, c: SpaceCtx, t: number, call: string): Result<StorageSpace> {
  if (running(st, c, t))
    return err('conflict', 'a job is running', { call, code: 9, fields: { job: 'running' } });
  const ex = extroot(st, c);
  if (!ex.revertable)
    return err('conflict', 'Orbo cannot turn this off', { call, code: 9, fields: { extroot: ex.state } });
  if (ex.state === 'active') st.stopAt = c.bootAt;
  else delete st.setup;
  delete st.job;
  return ok(space(st, c, t));
}

export function removeVolume(st: MockSpace, c: SpaceCtx, t: number, call: string): Result<StorageSpace> {
  const ex = extroot(st, c);
  if (ex.state !== 'off')
    return err('conflict', 'extra install space is in use', { call, code: 9, fields: { extroot: ex.state } });
  if (!st.volume)
    return err('not-found', 'no unused orbo_extra volume', {
      call,
      code: 4,
      fields: { volume: 'not-found' },
    });
  delete st.volume;
  return ok(space(st, c, t));
}
