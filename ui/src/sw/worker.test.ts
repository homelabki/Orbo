// The worker's events against fake caches and fetch (#256).
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const scope = 'https://192.168.1.1:8889/';
type Listener = (e: unknown) => void;

let listeners: Record<string, Listener>;
let store: Map<string, Map<string, Response>>;
let net: ReturnType<typeof vi.fn>;

function fakeCaches() {
  const open = async (name: string) => {
    let c = store.get(name);
    if (!c) store.set(name, (c = new Map()));
    const key = (r: Request | string) => (typeof r === 'string' ? r : r.url);
    return {
      match: async (r: Request | string) => c.get(key(r))?.clone(),
      put: async (r: Request | string, res: Response) => void c.set(key(r), res),
      addAll: async (urls: string[]) => {
        for (const u of urls) c.set(u, await (net as unknown as typeof fetch)(u));
      },
    };
  };
  return {
    open,
    keys: async () => [...store.keys()],
    delete: async (k: string) => store.delete(k),
  };
}

async function load() {
  listeners = {};
  vi.stubGlobal('self', {
    registration: { scope },
    clients: { claim: vi.fn(async () => {}) },
    skipWaiting: vi.fn(async () => {}),
    addEventListener: (t: string, fn: Listener) => (listeners[t] = fn),
  });
  vi.resetModules();
  await import('./worker');
}

/** Dispatches an event, returns what the worker waited on or answered with. */
async function fire(type: string, extra: Record<string, unknown> = {}) {
  let wait: Promise<unknown> | undefined;
  let answer: Promise<Response> | Response | undefined;
  const listener = listeners[type];
  if (!listener) throw new Error(`no ${type} listener`);
  listener({
    ...extra,
    waitUntil: (p: Promise<unknown>) => (wait = p),
    respondWith: (r: Promise<Response> | Response) => (answer = r),
  });
  await wait;
  return answer === undefined ? undefined : await answer;
}

const req = (path: string, init: { method?: string; mode?: string } = {}) =>
  ({ url: scope + path, method: init.method ?? 'GET', mode: init.mode ?? 'cors' }) as unknown as Request;

const html = '<script src="/assets/index-a.js"></script><link rel="stylesheet" href="/assets/style-b.css">';

beforeEach(async () => {
  store = new Map([
    ['orbo-shell-0.9.0', new Map()],
    ['someone-else', new Map()],
  ]);
  net = vi.fn(async (u: string | Request) => {
    const url = typeof u === 'string' ? u : u.url;
    return new Response(url === scope ? html : `body of ${url}`, { status: 200 });
  });
  vi.stubGlobal('caches', fakeCaches());
  vi.stubGlobal('fetch', net);
  await load();
});
afterEach(() => vi.unstubAllGlobals());

const current = `orbo-shell-${__ORBO_VERSION__}`;

describe('service worker (#256)', () => {
  it('install caches the shell index.html names, in this release’s cache', async () => {
    await fire('install');
    expect([...(store.get(current)?.keys() ?? [])].sort()).toEqual([
      scope + 'assets/index-a.js',
      scope + 'assets/style-b.css',
    ]);
    expect(net).toHaveBeenCalledWith(scope, { cache: 'no-cache' });
  });

  it('activate drops the older releases’ caches only', async () => {
    await fire('install');
    await fire('activate');
    expect([...store.keys()].sort()).toEqual([current, 'someone-else'].sort());
  });

  it('pages always come from the router, revalidated', async () => {
    const res = await fire('fetch', { request: req('', { mode: 'navigate' }) });
    expect(await res?.text()).toBe(html);
    expect(net).toHaveBeenCalledWith(scope, expect.objectContaining({ cache: 'no-cache' }));
    expect(store.get(current)).toBeUndefined();
  });

  it('an unreachable router shows the offline screen', async () => {
    net.mockRejectedValue(new TypeError('Failed to fetch'));
    const res = await fire('fetch', { request: req('', { mode: 'navigate' }) });
    expect(res?.status).toBe(503);
    const body = (await res?.text()) ?? '';
    expect(body).toContain('data-testid="offline"');
    expect(body).toContain(__ORBO_OFFLINE__.en.title);
  });

  it('hashed files come from the cache once fetched', async () => {
    const first = await fire('fetch', { request: req('assets/lib-x.js') });
    expect(await first?.text()).toBe(`body of ${scope}assets/lib-x.js`);
    net.mockRejectedValue(new TypeError('offline'));
    const again = await fire('fetch', { request: req('assets/lib-x.js') });
    expect(await again?.text()).toBe(`body of ${scope}assets/lib-x.js`);
  });

  it('API calls are left to the browser and never cached', async () => {
    expect(await fire('fetch', { request: req('ubus', { method: 'POST' }) })).toBeUndefined();
    expect(await fire('fetch', { request: req('ubus') })).toBeUndefined();
    expect(net).not.toHaveBeenCalled();
    expect(store.get(current)).toBeUndefined();
  });
});
