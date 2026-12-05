// #310: rpcd refuses a call whose arguments are not all declared in the plugin method's `args`
// (rpcd ucode.c rpc_ucode_validate_call_args: UBUS_STATUS_INVALID_ARGUMENT, before the plugin runs,
// so no error body). Every argument name the real backend sends in an object literal must be
// declared by the Orbo plugin method it calls. Runs in CI without a router.
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const repo = (p: string) => readFileSync(resolve(root, p), 'utf8');

const OPEN: Record<string, string> = { '{': '}', '(': ')', '[': ']' };

/** Index just past the string, template or comment starting at `i`, or `i` when there is none. */
function skipNonCode(src: string, i: number): number {
  const c = src[i];
  if (c === "'" || c === '"' || c === '`') {
    for (let j = i + 1; j < src.length; j++) {
      if (src[j] === '\\') j++;
      else if (src[j] === c) return j + 1;
    }
    return src.length;
  }
  if (c === '/' && src[i + 1] === '/') {
    const j = src.indexOf('\n', i);
    return j < 0 ? src.length : j;
  }
  if (c === '/' && src[i + 1] === '*') {
    const j = src.indexOf('*/', i + 2);
    return j < 0 ? src.length : j + 2;
  }
  return i;
}

/** Index of the bracket closing the one at `i`. */
function closing(src: string, i: number): number {
  const stack: string[] = [];
  for (let j = i; j < src.length;) {
    const k = skipNonCode(src, j);
    if (k !== j) {
      j = k;
      continue;
    }
    const c = src[j]!;
    if (OPEN[c]) stack.push(OPEN[c]);
    else if (c === stack[stack.length - 1]) {
      stack.pop();
      if (!stack.length) return j;
    }
    j++;
  }
  return src.length;
}

/** `src` split at its top-level commas (outside brackets, strings and comments). */
function topLevel(src: string): string[] {
  const parts: string[] = [];
  let start = 0;
  for (let j = 0; j < src.length;) {
    const k = skipNonCode(src, j);
    if (k !== j) {
      j = k;
      continue;
    }
    const c = src[j]!;
    if (OPEN[c]) {
      j = closing(src, j) + 1;
      continue;
    }
    if (c === ',') {
      parts.push(src.slice(start, j));
      start = j + 1;
    }
    j++;
  }
  parts.push(src.slice(start));
  return parts.map((p) => p.replace(/\/\/[^\n]*|\/\*[\s\S]*?\*\//g, '').trim()).filter(Boolean);
}

/** The object literals in an expression that are not values of another literal's keys. */
function literals(expr: string): string[] {
  const out: string[] = [];
  for (let j = 0; j < expr.length;) {
    const k = skipNonCode(expr, j);
    if (k !== j) {
      j = k;
      continue;
    }
    if (expr[j] === '{') {
      const end = closing(expr, j);
      out.push(expr.slice(j + 1, end));
      j = end + 1;
      continue;
    }
    j++;
  }
  return out;
}

/** The argument names an object literal's body names, spreads of literals included. */
function keys(body: string): string[] {
  return topLevel(body).flatMap((entry) => {
    if (entry.startsWith('...')) return literals(entry.slice(3)).flatMap(keys);
    const m = /^(?:([A-Za-z_$][\w$]*)|'([^']+)'|"([^"]+)")\s*(?::|$)/.exec(entry);
    return m ? [m[1] ?? m[2] ?? m[3]!] : [];
  });
}

/** Plugin object → method → declared argument names (router/ucode/*.uc). */
function signatures(): Map<string, Map<string, Set<string>>> {
  const out = new Map<string, Map<string, Set<string>>>();
  for (const f of readdirSync(resolve(root, 'router/ucode')).filter((n) => n.endsWith('.uc'))) {
    const src = repo(`router/ucode/${f}`);
    const obj = /^\s*'(orbo\.\w+)':\s*\{/m.exec(src);
    if (!obj) continue;
    const methods = new Map<string, Set<string>>();
    for (const m of src.slice(obj.index).matchAll(/(\w+):\s*\{\s*args:\s*\{/g)) {
      const at = obj.index + m.index + m[0].length - 1;
      methods.set(m[1]!, new Set(keys(src.slice(at + 1, closing(src, at)))));
    }
    out.set(obj[1]!, methods);
  }
  return out;
}

interface Sent {
  call: string;
  args: string[];
}

/** Every `call('orbo.x', 'method', <args>)` in the real backend with the names its literals send. */
function sentByBackend(): Sent[] {
  const src = repo('ui/src/api/backend.ts');
  const out: Sent[] = [];
  for (const m of src.matchAll(/\bcall(?:<[^>]*>)?\(\s*'(orbo\.\w+)',\s*'(\w+)'\s*(,?)/g)) {
    const call = `${m[1]} ${m[2]}`;
    if (!m[3]) {
      out.push({ call, args: [] });
      continue;
    }
    // The call's own parentheses: its third argument is the second top-level comma's part.
    const paren = src.indexOf('(', m.index);
    const parts = topLevel(src.slice(paren + 1, closing(src, paren)));
    out.push({ call, args: literals(parts[2] ?? '').flatMap(keys) });
  }
  return out;
}

describe('plugin signatures (#310)', () => {
  const sigs = signatures();
  const sent = sentByBackend();

  it('reads the plugins and the backend', () => {
    expect(sigs.get('orbo.terminal')?.get('open')).toEqual(new Set(['tls', 'host']));
    expect(sent.find((s) => s.call === 'orbo.terminal open')?.args).toEqual(['tls', 'host']);
    expect(sent.find((s) => s.call === 'orbo.clients block')?.args).toEqual(['mac', 'label']);
    expect(sent.length).toBeGreaterThan(80);
  });

  it('every argument the backend sends is declared by the plugin method', () => {
    const missing = sent.flatMap(({ call, args }) => {
      const [obj, method] = call.split(' ') as [string, string];
      const sig = sigs.get(obj)?.get(method);
      return sig ? args.filter((a) => !sig.has(a)).map((a) => `${call}: ${a}`) : [];
    });
    expect(missing).toEqual([]);
  });
});
