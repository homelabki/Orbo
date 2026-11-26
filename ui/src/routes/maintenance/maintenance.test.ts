// Maintenance (#65): chunked uploads within the router's limits, base64 helpers, and the page on the
// mock backend.
import { cleanup, render, screen } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '$api';
import { backend, resetDemo } from '../../mock/backend';
import { DEMO_BACKUP } from '../../mock/system';
import { fromBase64, rawChunk, toBase64, upload } from './upload';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
});
afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

describe('upload', () => {
  it('base64 round trip and chunk size under the limit', () => {
    const bytes = new Uint8Array(70_000).map((_, i) => (i * 7) & 255);
    expect(fromBase64(toBase64(bytes))).toEqual(bytes);
    expect(rawChunk(49_152)).toBe(36_864);
    expect(toBase64(bytes.subarray(0, rawChunk(49_152))).length).toBeLessThanOrEqual(49_152);
  });

  it('sends a file in chunks and reports progress', async () => {
    const st = unwrap(await backend.maintenance.status());
    const data = new Uint8Array(2 * 1024 * 1024).fill(65);
    const seen: number[] = [];
    const r = unwrap(
      await upload(backend, 'firmware', data, { chunkMax: st.chunk_max, onProgress: (s) => seen.push(s) }),
    );
    expect([r.state, r.received]).toEqual(['complete', data.length]);
    expect(seen.at(-1)).toBe(data.length);
    expect(seen.length).toBe(Math.ceil(data.length / rawChunk(st.chunk_max)));
    expect(unwrap(await backend.maintenance.firmwareCheck()).check?.ok).toBe(true);
  });

  it('a backup upload restores through the wizard', async () => {
    const st = unwrap(await backend.maintenance.status());
    unwrap(await upload(backend, 'backup', fromBase64(DEMO_BACKUP), { chunkMax: st.chunk_max }));
    expect(unwrap(await backend.wizard.restore({ upload: true })).status.state).toBe('staged');
  });
});

describe('Maintenance page', () => {
  it('renders the cards', async () => {
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByRole('heading', { name: /OpenWrt 25\.12\.0, running for/ })).toBeTruthy();
    for (const title of ['Backup', 'Firmware', 'Scheduled restart', 'Restart', 'Factory reset'])
      expect(screen.getAllByText(title).length).toBeGreaterThan(0);
  });
});
