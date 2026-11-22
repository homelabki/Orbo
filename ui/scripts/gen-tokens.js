#!/usr/bin/env node
// Generates src/lib/tokens/tokens.css from src/lib/tokens/tokens.json (the Orbo design system export).
//   node scripts/gen-tokens.js          write the file
//   node scripts/gen-tokens.js --check  exit 1 if the file is out of date
// The output has three parts:
//   1. CSS custom properties named exactly like the design system (--bg, --surface, --space-4, --radius-md...),
//      light on :root, dark on [data-theme='dark'] and, when no theme is forced, under prefers-color-scheme: dark.
//   2. A Tailwind v4 `@theme inline` block mapping them to utilities (bg-surface, text-ink, rounded-lg, shadow-1...).
//   3. The type styles as Tailwind utilities (text-display, text-body, text-mono...).
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const IND = '  ';

/** @param {any} tokens parsed tokens.json */
export function render(tokens) {
  const colors = tokens.color.tokens;
  const shadows = tokens.shadow.tokens;
  const themed = [...colors, ...shadows];
  const scalar = [...tokens.spacing.tokens, ...tokens.radius.tokens, ...tokens.size.tokens];
  const fam = tokens.type.families;
  const styles = tokens.type.groups.flatMap((g) => g.styles.map((s) => ({ family: g.family, ...s })));

  const vars = (/** @type {'light'|'dark'} */ theme, pad = IND) =>
    themed.map((t) => `${pad}--${t.name}: ${t.value[theme]};`).join('\n');

  const out = [];
  out.push(
    '/* Orbo design tokens. GENERATED from tokens.json by scripts/gen-tokens.js: do not edit, run `npm run tokens`. */',
    '',
    '/* Light is the default; [data-theme] forces a theme, otherwise the OS preference applies. */',
    ":root,\n[data-theme='light'] {",
    `${IND}color-scheme: light;`,
    vars('light'),
    '}',
    '@media (prefers-color-scheme: dark) {',
    `${IND}:root:not([data-theme='light']) {`,
    `${IND}${IND}color-scheme: dark;`,
    vars('dark', IND + IND),
    `${IND}}`,
    '}',
    "[data-theme='dark'] {",
    `${IND}color-scheme: dark;`,
    vars('dark'),
    '}',
    ':root {',
    ...scalar.map((t) => `${IND}--${t.name}: ${t.value};`),
    `${IND}--font-sans: ${fam.sans};`,
    `${IND}--font-mono: ${fam.mono};`,
    '}',
    '',
    '/* Tailwind utilities: bg-surface, text-ink, border-border, rounded-md, shadow-1, font-mono, h-control-md...',
    "   Spacing keeps Tailwind's 4 px scale, which equals the space-N tokens (p-4 = space-4 = 16px). */",
    '@theme inline {',
    `${IND}--color-*: initial;`,
    ...colors.map((t) => `${IND}--color-${t.name}: var(--${t.name});`),
    `${IND}--shadow-*: initial;`,
    ...shadows.map((t) => `${IND}--shadow-${t.name.replace(/^shadow-/, '')}: var(--${t.name});`),
    `${IND}--radius-*: initial;`,
    ...tokens.radius.tokens.map((t) => `${IND}--radius-${t.name.replace(/^radius-/, '')}: var(--${t.name});`),
    ...tokens.size.tokens.map((t) => `${IND}--spacing-${t.name}: var(--${t.name});`),
    `${IND}--font-sans: var(--font-sans);`,
    `${IND}--font-mono: var(--font-mono);`,
    '}',
    '',
    '/* Type styles, named as in the design system. */',
  );
  for (const s of styles) {
    out.push(`@utility ${s.name} {`);
    out.push(`${IND}font-family: var(--font-${s.family});`);
    out.push(`${IND}font-size: ${s.fontSize};`);
    out.push(`${IND}line-height: ${s.lineHeight};`);
    out.push(`${IND}font-weight: ${s.fontWeight};`);
    if (s.letterSpacing) out.push(`${IND}letter-spacing: ${s.letterSpacing};`);
    if (s.name === 'text-overline') out.push(`${IND}text-transform: uppercase;`);
    if (s.name === 'text-figure') out.push(`${IND}font-variant-numeric: tabular-nums;`);
    out.push('}');
  }
  return out.join('\n') + '\n';
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const dir = fileURLToPath(new URL('../src/lib/tokens/', import.meta.url));
  const css = render(JSON.parse(readFileSync(dir + 'tokens.json', 'utf8')));
  const target = dir + 'tokens.css';
  if (process.argv.includes('--check')) {
    let current = '';
    try {
      current = readFileSync(target, 'utf8');
    } catch {
      /* missing */
    }
    if (current !== css) {
      console.error('tokens.css is out of date: run `npm run tokens`.');
      process.exit(1);
    }
  } else {
    writeFileSync(target, css);
    console.log(`wrote ${target}`);
  }
}
