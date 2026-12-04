// Home-screen icons (#256): the Satellite O in white on Orbo Blue, rendered to PNG by Playwright's
// Chromium (already a dev dependency for e2e). Run `node scripts/gen-icons.mjs` after changing the
// drawing; the files in public/icons/ are committed.
//   icon.svg                  purpose "any": rounded square, transparent corners. No "any" PNGs
//                             (6 KB at 192 px, 18 KB at 512 px of the size budget): browsers take the
//                             SVG, and Android's installer the maskable PNG.
//   icon-maskable-512.png     purpose "maskable": full bleed, the mark inside the 80 % safe zone
//                             (Android's install and splash screen icon)
//   apple-touch-icon.png      180 px, full bleed (iOS rounds the corners itself)
import { chromium } from '@playwright/test';
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const BLUE = '#2B55E8';
const out = fileURLToPath(new URL('../public/icons/', import.meta.url));

// The mark in its 64-unit box (src/lib/components/Logo.svelte), white with a blue cutout.
const mark =
  '<circle cx="32" cy="32" r="22" fill="none" stroke="#fff" stroke-width="7"/>' +
  `<circle cx="48.5" cy="15.5" r="7.5" fill="#fff" stroke="${BLUE}" stroke-width="4"/>`;

function svg(size, { rounded, scale }) {
  const box = size * scale;
  const off = (size - box) / 2;
  const rx = rounded ? size * 0.22 : 0;
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 ${size} ${size}">` +
    `<rect width="${size}" height="${size}" rx="${rx}" fill="${BLUE}"/>` +
    `<g transform="translate(${off} ${off}) scale(${box / 64})">${mark}</g></svg>`
  );
}

const any = { rounded: true, scale: 0.72 };
const icons = [
  ['icon-maskable-512.png', 512, { rounded: false, scale: 0.6 }],
  ['apple-touch-icon.png', 180, { rounded: false, scale: 0.66 }],
];

writeFileSync(out + 'icon.svg', svg(512, any) + '\n');
const browser = await chromium.launch();
const page = await browser.newPage();
for (const [name, size, opts] of icons) {
  await page.setViewportSize({ width: size, height: size });
  await page.setContent(`<style>html,body{margin:0;background:transparent}</style>${svg(size, opts)}`);
  await page.locator('svg').screenshot({ path: out + name, omitBackground: true });
}
await browser.close();
