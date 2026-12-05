// Speed test runs (#61, shared with the Internet page #309): the router's test status, followed every
// 1.5 s while it runs, with start and stop. Create it during component init (it uses `$effect`).
import { untrack } from 'svelte';
import { backend, type SpeedtestStatus } from '$api';
import { t } from '$i18n';
import { describeError, formatSize } from '$lib/states/describe';
import { resource } from '$lib/states/resource.svelte';
import { toast } from '$lib/toast.svelte';

export interface SpeedtestRun {
  readonly status: SpeedtestStatus | undefined;
  readonly running: boolean;
  /** A start request is in flight. */
  readonly starting: boolean;
  /** Starts a test on `iface` (default: the main line). */
  start(iface?: string): Promise<void>;
  cancel(): Promise<void>;
}

/** `onend` runs when a test the page saw running stops (done, failed or stopped). */
export function speedtestRun(opts: { onend?: () => void } = {}): SpeedtestRun {
  const test = resource(() => backend.speedtest.status());
  let starting = $state(false);
  let wasRunning = false;

  $effect(() => {
    const running = test.data?.state === 'running';
    untrack(() => {
      if (wasRunning && !running) opts.onend?.();
      wasRunning = running;
    });
    if (!running) return;
    const id = setTimeout(() => void test.reload(), 1500);
    return () => clearTimeout(id);
  });

  return {
    get status() {
      return test.data;
    },
    get running() {
      return test.data?.state === 'running';
    },
    get starting() {
      return starting;
    },
    async start(iface?: string) {
      starting = true;
      const r = await backend.speedtest.start(iface ? { iface } : undefined);
      starting = false;
      if (r.ok) test.data = r.data;
      else toast({ tone: 'danger', title: t('qos.test.failed'), body: describeError(r.error).reason });
    },
    async cancel() {
      const r = await backend.speedtest.cancel();
      if (r.ok) test.data = r.data;
    },
  };
}

/** The data a test uses, as "1.2 GB" or "850 MB". */
export const dataSize = (b: number) =>
  b >= 1e9 ? t('unit.gb', { n: Math.round(b / 1e8) / 10 }) : formatSize(b);
