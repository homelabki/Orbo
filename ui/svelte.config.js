import { vitePreprocess } from '@sveltejs/vite-plugin-svelte';
import { createHash } from 'node:crypto';
import { relative } from 'node:path';

// Scoped CSS class (#238): a short name from the component's path ("s" + 4 base-36 characters) instead
// of Svelte's default "svelte-" + hash. It is repeated on every scoped selector and element (about 2,900
// times), so the UI is about 3 KB gzipped smaller. Stable across builds; two components that draw the
// same name stop the build.
const names = new Map();
function cssHash({ filename }) {
  const file = relative(import.meta.dirname, filename);
  const n = parseInt(createHash('sha1').update(file).digest('hex').slice(0, 8), 16) % 36 ** 4;
  const name = 's' + n.toString(36).padStart(4, '0');
  const other = names.get(name);
  if (other && other !== file)
    throw new Error(`cssHash: ${file} and ${other} both get ${name}, change cssHash`);
  names.set(name, file);
  return name;
}

export default {
  preprocess: vitePreprocess(),
  // discloseVersion: no `window.__svelte.v` registration in the bundle (#238).
  compilerOptions: { runes: true, cssHash, discloseVersion: false },
};
