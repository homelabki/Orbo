// Public address (#426): one `orbo.pubip status` for every uplink card, read again only while a lookup
// runs or when `key` (the lines' own addresses) changes. Create it during component init.
import { untrack } from 'svelte';
import { backend, type PublicAddressStatus, type UplinkId } from '$api';
import { t } from '$i18n';
import { canWrite } from '$lib/access.svelte';
import { describeError } from '$lib/states/describe';
import { resource } from '$lib/states/resource.svelte';
import { toast } from '$lib/toast.svelte';

export interface PublicAddresses {
  readonly status: PublicAddressStatus | undefined;
  /** A request to the router is in flight. */
  readonly busy: boolean;
  lookup(id: UplinkId): Promise<void>;
  setAuto(on: boolean): Promise<void>;
}

export function publicAddresses(key: () => string): PublicAddresses {
  const res = resource(() => backend.pubip.status(), { connection: null });
  let busy = $state(false);
  /** Lines the automatic mode already caught up with on this visit: never in a loop. */
  const caughtUp: string[] = [];

  async function send(title: string, req: () => ReturnType<typeof backend.pubip.status>) {
    busy = true;
    const r = await req();
    busy = false;
    if (r.ok) res.data = r.data;
    else toast({ tone: 'danger', title, body: describeError(r.error).reason });
  }
  const lookup = (id: UplinkId) => send(t('internet.pubip.failed'), () => backend.pubip.lookup(id));

  let seen: string | null = null;
  $effect(() => {
    const k = key();
    untrack(() => {
      if (seen !== null && k !== seen) void res.reload();
      seen = k;
    });
  });

  $effect(() => {
    if (!res.data?.lines.some((l) => l.running)) return;
    const id = setTimeout(() => void res.reload(), 1500);
    return () => clearTimeout(id);
  });

  // Automatic mode: a change too soon after the last lookup was left for later; this is later.
  $effect(() => {
    const line = res.data?.lines.find((l) => l.due && !caughtUp.includes(l.interface));
    if (!line || busy || !canWrite()) return;
    caughtUp.push(line.interface);
    untrack(() => void lookup(line.interface));
  });

  return {
    get status() {
      return res.data;
    },
    get busy() {
      return busy;
    },
    lookup,
    setAuto: (on) => send(t('internet.pubip.autoFailed'), () => backend.pubip.configure(on)),
  };
}
