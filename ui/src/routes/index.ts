// Route table, built from the files in this folder (see ui/README.md › Screens and routes):
//   src/routes/<id>/Page.svelte    a screen inside the app shell, at #/<id> and #/<id>/<params…>
//   src/routes/<id>/Screen.svelte  a full-screen view without the shell (setup wizard), at #/<id>/…
// Both are lazy-loaded: each screen is its own chunk, fetched the first time it is opened.
// A nav item (nav.ts) without a Page.svelte yet shows the "coming soon" placeholder; anything else is a 404.
import type { Component } from 'svelte';
import { HOME, navItem, type NavItem } from './nav';
import type { Route } from '$lib/router.svelte';

/** Props every routed screen receives. */
export interface PageProps {
  /** Path segments after the screen id: `#/clients/aa:bb` → `['aa:bb']`. */
  params: string[];
  query: URLSearchParams;
}

export type ScreenModule = { default: Component<PageProps> };
type Loader = () => Promise<ScreenModule>;

const byId = (files: Record<string, Loader>) =>
  Object.fromEntries(Object.entries(files).map(([path, load]) => [path.split('/')[1]!, load]));

const pages = byId(import.meta.glob<ScreenModule>('./*/Page.svelte'));
const screens = byId(import.meta.glob<ScreenModule>('./*/Screen.svelte'));

export type Resolved =
  | { kind: 'page'; id: string; nav?: NavItem; load: Loader; params: string[] }
  | { kind: 'screen'; id: string; load: Loader; params: string[] }
  | { kind: 'soon'; id: string; nav: NavItem }
  | { kind: 'not-found'; id: string };

export function resolve(route: Pick<Route, 'segments'>, files = { pages, screens }): Resolved {
  const [id = HOME, ...params] = route.segments;
  const nav = navItem(id);
  const page = files.pages[id];
  if (page) return { kind: 'page', id, nav, load: page, params };
  const screen = files.screens[id];
  if (screen) return { kind: 'screen', id, load: screen, params };
  if (nav && params.length === 0) return { kind: 'soon', id, nav };
  return { kind: 'not-found', id };
}

/** Cache module promises so going back to a screen does not show the loading state again. */
const loaded = new Map<Loader, Promise<ScreenModule>>();
export function load(loader: Loader): Promise<ScreenModule> {
  let p = loaded.get(loader);
  if (!p) {
    p = loader();
    loaded.set(loader, p);
    p.catch(() => loaded.delete(loader));
  }
  return p;
}
