// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { render } from '../../../scripts/gen-tokens.js';
import tokens from './tokens.json';

const css = readFileSync(fileURLToPath(new URL('./tokens.css', import.meta.url)), 'utf8');
type Theme = 'light' | 'dark';
const color = (name: string, theme: Theme): string => {
  const tok = tokens.color.tokens.find((t) => t.name === name);
  if (!tok) throw new Error(`no token ${name}`);
  return tok.value[theme];
};

function luminance(hex: string): number {
  const n = parseInt(hex.slice(1), 16);
  const ch = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map((c) => {
    const s = c / 255;
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * ch[0]! + 0.7152 * ch[1]! + 0.0722 * ch[2]!;
}
function contrast(a: string, b: string): number {
  const [x, y] = [luminance(a), luminance(b)].sort((p, q) => q - p);
  return (x! + 0.05) / (y! + 0.05);
}

describe('tokens.css', () => {
  it('is generated from tokens.json (run `npm run tokens`)', () => {
    expect(css).toBe(render(tokens));
  });

  it('defines every design-system token by its exact name, in both themes', () => {
    for (const t of tokens.color.tokens) {
      expect(css).toContain(`--${t.name}: ${t.value.light};`);
      expect(css).toContain(`--${t.name}: ${t.value.dark};`);
    }
    for (const t of [...tokens.spacing.tokens, ...tokens.radius.tokens, ...tokens.size.tokens]) {
      expect(css).toContain(`--${t.name}: ${t.value};`);
    }
  });
});

// WCAG 2.1 AA: 4.5:1 for text, 3:1 for borders, icons and focus rings, in both themes.
const surfaces = ['bg', 'surface', 'surface-sunken', 'surface-raised'];
const text: Array<[string, string]> = [
  ...surfaces.flatMap((s) => [['ink', s] as [string, string], ['ink-muted', s] as [string, string]]),
  ['on-accent', 'accent'],
  ['on-accent', 'accent-hover'],
  ['accent', 'surface'],
  ['accent-ink', 'accent-tint'],
  ['ink', 'accent-tint'],
  ['success', 'success-tint'],
  ['warning', 'warning-tint'],
  ['danger', 'danger-tint'],
  ['ink', 'success-tint'],
  ['ink', 'warning-tint'],
  ['ink', 'danger-tint'],
  ['danger', 'surface'],
  ['on-danger', 'danger'],
  ['ink-muted', 'success-tint'],
  ...['wan', 'wan2', 'lan', 'guest', 'iot', 'tv', 'off'].map(
    (r) => ['on-role', `role-${r}`] as [string, string],
  ),
  ['chassis-ink', 'chassis'],
];
const nonText: Array<[string, string]> = [
  ...surfaces.map((s) => ['focus-ring', s] as [string, string]),
  ['border-strong', 'surface'],
  ['accent', 'surface'],
  // PortPanel draws its focus ring and selection in chassis-ink: the chassis is dark in both themes.
  ['chassis-ink', 'chassis'],
];

describe.each(['light', 'dark'] as Theme[])('contrast in %s', (theme) => {
  it.each(text)('%s on %s ≥ 4.5:1', (fg, bg) => {
    expect(contrast(color(fg, theme), color(bg, theme))).toBeGreaterThanOrEqual(4.5);
  });
  it.each(nonText)('%s on %s ≥ 3:1', (fg, bg) => {
    expect(contrast(color(fg, theme), color(bg, theme))).toBeGreaterThanOrEqual(3);
  });
});
