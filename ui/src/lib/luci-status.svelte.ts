// luci links (#222): whether LuCI is installed and on which ports (`maintenance.status().luci`, #201),
// loaded once per page after sign-in. LuCI links stay hidden until it is known to be there.
import { backend, type LuciStatus } from '$api';
import { luciPage, luciUrl } from './luci';

const state = $state<{ status: LuciStatus | null }>({ status: null });
let loading: Promise<void> | null = null;

/** Loads LuCI's status once; a failed call is retried by the next caller. */
export function loadLuci(): Promise<void> {
  loading ??= backend.maintenance.status().then(
    (r) => {
      if (r.ok) state.status = r.data.luci;
      else loading = null;
    },
    () => {
      loading = null;
    },
  );
  return loading;
}

export const luci = {
  /** Null until loaded. */
  get status(): LuciStatus | null {
    return state.status;
  },
  /** False until known installed. */
  get installed(): boolean {
    return state.status?.installed ?? false;
  },
  /** LuCI's home on the ports of `uhttpd.main`. */
  get url(): string {
    return luciUrl(undefined, undefined, state.status ?? undefined);
  },
  /** A LuCI page; in the demo, `demoDoc`. */
  page(path: string, demoDoc: string): string {
    return luciPage(path, demoDoc, undefined, undefined, state.status ?? undefined);
  },
};

/** Tests: forget the cached status. */
export function resetLuci(): void {
  state.status = null;
  loading = null;
}
