// The rpcd ACL (router/acl/orbo.json) must grant exactly the ubus calls listed in docs/api.md:
// every documented call is allowed, nothing else is. Runs in CI without a router.
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const repo = (p: string) => readFileSync(resolve(root, p), 'utf8');

interface Scope {
  ubus?: Record<string, string[]>;
  uci?: string[];
}
type Acl = Record<string, { description: string; read?: Scope; write?: Scope }>;

const acl = JSON.parse(repo('router/acl/orbo.json')) as Acl;
const group = acl.orbo!;

/** "object method" for every ubus grant in a scope. */
function grants(scope: Scope | undefined): string[] {
  return Object.entries(scope?.ubus ?? {}).flatMap(([obj, fns]) => fns.map((f) => `${obj} ${f}`));
}

/** Every ubus call documented in docs/api.md. */
function documented(): Set<string> {
  const calls = new Set<string>();
  let section = '';
  for (const line of repo('docs/api.md').split('\n')) {
    const h = /^## (.+)$/.exec(line);
    if (h) {
      section = h[1]!;
      continue;
    }
    if (!line.startsWith('| `')) continue;
    const cols = line.split('|').map((c) => c.trim());
    if (section === 'OpenWrt objects') {
      const m = /^`([\w.-]+) (\w+)`$/.exec(cols[2] ?? '');
      if (m) calls.add(`${m[1]} ${m[2]}`);
      continue;
    }
    const plugin = /^`(orbo\.\w+)`/.exec(section);
    const m = /^`(\w+)`$/.exec(cols[1] ?? '');
    if (plugin && m) calls.add(`${plugin[1]} ${m[1]}`);
  }
  return calls;
}

/** Every ubus call the real backend makes. */
function usedByBackend(): Set<string> {
  const src = repo('ui/src/api/backend.ts');
  const calls = new Set<string>();
  for (const m of src.matchAll(/call(?:<[^>]*>)?\(\s*'([\w.-]+)',\s*'(\w+)'/g)) calls.add(`${m[1]} ${m[2]}`);
  for (const m of src.matchAll(/status\('(\w+)'/g)) calls.add(`orbo.apply ${m[1]}`);
  return calls;
}

describe('rpcd ACL router/acl/orbo.json', () => {
  it('defines a single "orbo" group with read and write scopes', () => {
    expect(Object.keys(acl)).toEqual(['orbo']);
    expect(typeof group.description).toBe('string');
    expect(Object.keys(group).sort()).toEqual(['description', 'read', 'write']);
    for (const scope of [group.read, group.write]) {
      expect(Object.keys(scope ?? {}).every((k) => k === 'ubus' || k === 'uci')).toBe(true);
      for (const fns of Object.values(scope?.ubus ?? {})) {
        expect(Array.isArray(fns) && fns.length > 0).toBe(true);
        expect(new Set(fns).size).toBe(fns.length);
      }
    }
  });

  it('never uses wildcards', () => {
    expect(JSON.stringify(acl)).not.toMatch(/\*/);
  });

  it('grants exactly the documented ubus calls', () => {
    const granted = [...grants(group.read), ...grants(group.write)];
    expect(new Set(granted).size).toBe(granted.length); // no call in both read and write
    expect(new Set(granted)).toEqual(documented());
  });

  it('covers every call the router backend makes', () => {
    const granted = new Set([...grants(group.read), ...grants(group.write)]);
    for (const c of usedByBackend()) expect(granted, c).toContain(c);
  });

  it('keeps mutating calls in the write scope', () => {
    const write = new Set(grants(group.write));
    for (const c of [
      'system reboot',
      'orbo.apply stage',
      'orbo.apply apply',
      'orbo.apply keep',
      'orbo.apply revert',
    ])
      expect(write, c).toContain(c);
  });

  it('lets the safe-apply engine stage exactly the writable UCI configs', () => {
    const m = /^const CONFIGS = \[([^\]]*)\]/m.exec(repo('router/lib/orbo/safeapply.uc'));
    const configs = [...(m?.[1] ?? '').matchAll(/'([\w-]+)'/g)].map((x) => x[1]);
    expect(configs.sort()).toEqual([...(group.write?.uci ?? [])].sort());
  });

  it('can read every UCI config it can write, and nothing outside the core configs', () => {
    const read = group.read?.uci ?? [];
    const write = group.write?.uci ?? [];
    for (const c of write) expect(read).toContain(c);
    // LuCI's and rpcd's own configs stay out of reach.
    for (const c of [...read, ...write]) expect(['luci', 'rpcd', 'uhttpd', 'dropbear']).not.toContain(c);
  });
});

// mesh (#30): the one call a node makes before it has a login on the main router.
describe('rpcd ACL router/acl/orbo-mesh-pair.json', () => {
  const pair = JSON.parse(repo('router/acl/orbo-mesh-pair.json')) as Acl;

  it("grants rpcd's unauthenticated session orbo.mesh pair and nothing else", () => {
    expect(Object.keys(pair)).toEqual(['unauthenticated']);
    const g = pair.unauthenticated!;
    expect(Object.keys(g).sort()).toEqual(['description', 'read']);
    expect(g.read).toEqual({ ubus: { 'orbo.mesh': ['pair'] } });
  });

  it('keeps pair out of the logged-in orbo group and the documented UI calls', () => {
    expect([...grants(group.read), ...grants(group.write)]).not.toContain('orbo.mesh pair');
    expect(documented()).not.toContain('orbo.mesh pair');
  });
});
