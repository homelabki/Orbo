// First-load timing of the demo build (#72): sign-in screen, then sign-in → dashboard rendered with
// data, on a throttled CPU and a home-Wi-Fi-like link, with an empty cache. The demo answers from an
// in-browser mock, so this measures the UI's own cost (download, parse, render), not the router's.
//   npm run build:demo && npx vite preview --mode demo --outDir dist-demo --port 4399 &
//   node scripts/measure-load.mjs http://localhost:4399/demo/ [cpu-slowdown=4] [runs=5]
import { chromium } from '@playwright/test';

const [url = 'http://localhost:4173/demo/', cpu = '4', runs = '5'] = process.argv.slice(2);
const browser = await chromium.launch();
const results = [];
for (let i = 0; i < +runs; i++) {
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: +cpu });
  // 20 Mbit/s, 20 ms: a phone on Wi-Fi a room away from the router.
  await cdp.send('Network.emulateNetworkConditions', {
    offline: false,
    latency: 20,
    downloadThroughput: (20e6 / 8) | 0,
    uploadThroughput: (10e6 / 8) | 0,
  });
  let bytes = 0;
  page.on('requestfinished', async (r) => {
    bytes += (await r.sizes()).responseBodySize;
  });
  const t0 = Date.now();
  await page.goto(url);
  await page.getByRole('button', { name: 'Sign in' }).waitFor();
  const login = Date.now() - t0;
  await page.getByLabel('Password', { exact: true }).fill('demo');
  const t1 = Date.now();
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByText('Download now').waitFor();
  await page.getByRole('switch', { name: 'Guest Wi-Fi' }).waitFor();
  const dash = Date.now() - t1;
  results.push({ login, dash, kb: Math.round(bytes / 1024) });
  await ctx.close();
}
await browser.close();
const med = (k) => results.map((r) => r[k]).sort((a, b) => a - b)[results.length >> 1];
console.log(`CPU ${cpu}x slower, 20 Mbit/s, 20 ms, cold cache, ${runs} runs (median):`);
console.log(`  sign-in screen ready: ${med('login')} ms`);
console.log(`  sign-in → dashboard with data: ${med('dash')} ms`);
console.log(`  transferred (uncompressed, as uhttpd serves it): ${med('kb')} KB`);
