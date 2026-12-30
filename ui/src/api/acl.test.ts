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
/** reconnect token (#237), Wi-Fi sync (#354): what rpcd gives every session, the null one included. */
const anon = acl.unauthenticated!;
/** family accounts (#263): pause / resume a parental group, nothing else. */
const family = acl['orbo-family']!;

/** two-step (#395): all an account with two-step sign-in may call before its code is checked. */
const step = acl['orbo-twostep']!;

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
  it('defines the "orbo" group with read and write scopes, and two unauthenticated calls (#237, #354)', () => {
    expect(Object.keys(acl)).toEqual(['orbo', 'orbo-family', 'orbo-twostep', 'unauthenticated']);
    expect(Object.keys(anon).sort()).toEqual(['description', 'read']);
    expect(anon.read).toEqual({
      ubus: { 'orbo.apply': ['reconnect'], 'orbo.wifisync': ['pull'] },
    });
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
    const granted = [...grants(group.read), ...grants(group.write), ...grants(anon.read)];
    expect(new Set(granted).size).toBe(granted.length); // no call in both read and write
    const famWrite = grants(family.write);
    expect(new Set([...granted, ...famWrite, ...grants(step.read)])).toEqual(documented());
  });

  it('gives the family group (#263) the Parental status and pause / resume of a group, nothing else', () => {
    expect(Object.keys(family).sort()).toEqual(['description', 'read', 'write']);
    expect(grants(family.read).sort()).toEqual([
      'orbo.parental status',
      'session access',
      'session destroy',
      'system board',
    ]);
    expect(grants(family.write)).toEqual(['orbo.parental pauseGroup', 'orbo.parental resumeGroup']);
    // No UCI, no safe apply: orbo.apply apply/keep act on every staged config.
    expect(family.read?.uci).toBeUndefined();
    expect(family.write?.uci).toBeUndefined();
    // Its reads are reads of the orbo group too; its writes are its own.
    const orbo = new Set([...grants(group.read), ...grants(group.write)]);
    for (const c of grants(family.read)) expect(orbo, c).toContain(c);
    for (const c of grants(family.write)) expect(orbo, c).not.toContain(c);
  });

  // two-step sign-in (#395): a new group must go behind the code too (accounts.uc GATED).
  it('puts every group behind the code but the second step itself and the null session', () => {
    expect(Object.keys(step).sort()).toEqual(['description', 'read']);
    expect(step.read).toEqual({
      ubus: { session: ['access', 'destroy'], 'orbo.twostep': ['challenge', 'verify'] },
    });
    const m = /^const GATED = \[([^\]]*)\]/m.exec(repo('router/lib/orbo/accounts.uc'));
    const gated = [...(m?.[1] ?? '').matchAll(/'([\w-]+)'/g)].map((x) => x[1]);
    expect(gated.sort()).toEqual(
      Object.keys(acl)
        .filter((g) => g !== 'unauthenticated' && g !== 'orbo-twostep')
        .sort(),
    );
    // Nothing the second step needs is behind it, nothing behind it is in the open part.
    const open = new Set([...grants(step.read), ...grants(anon.read)]);
    for (const c of [...grants(group.read), ...grants(group.write), ...grants(family.write)])
      if (!c.startsWith('session ')) expect(open, c).not.toContain(c);
  });

  it('covers every call the router backend makes', () => {
    const granted = new Set([
      ...grants(group.read),
      ...grants(group.write),
      ...grants(anon.read),
      ...grants(family.write),
      ...grants(step.read),
    ]);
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
      'orbo.apply reconnectToken', // reconnect token (#237): only a signed-in session issues one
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
