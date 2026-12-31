import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { backend } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend as mock, resetDemo } from '../../../mock/backend';
import Welcome from '../steps/Welcome.svelte';
import { toBase64 } from '../../maintenance/upload';
import { MAX_BASE64, MAX_BYTES, checkArchive } from './restore';

const gz = (n: number) => {
  const b = new Uint8Array(n);
  b[0] = 0x1f;
  b[1] = 0x8b;
  return b;
};

describe('restore checks', () => {
  it('accepts a gzip file that fits through /ubus once base64 encoded', () => {
    expect(checkArchive(gz(20_000))).toBeNull();
    expect(checkArchive(gz(MAX_BYTES))).toBeNull();
    expect(toBase64(gz(MAX_BYTES)).length).toBeLessThanOrEqual(MAX_BASE64);
    expect(checkArchive(gz(MAX_BYTES + 1))).toBe('too-big');
    expect(checkArchive(new Uint8Array(0))).toBe('empty');
    expect(checkArchive(new Uint8Array([0x50, 0x4b, 3, 4]))).toBe('not-gzip');
    expect(toBase64(new Uint8Array([0x1f, 0x8b, 0x08]))).toBe('H4sI');
  });
});

describe('Welcome step', () => {
  let valid = false;

  function mount() {
    render(Welcome, {
      draft: undefined,
      onChange: () => {},
      onValid: (v: boolean) => (valid = v),
      goTo: () => {},
      registerNext: () => {},
      setView: () => {},
    });
  }

  async function upload(bytes: Uint8Array, name = 'backup.tar.gz') {
    const file = new File([bytes as BlobPart], name, { type: 'application/gzip' });
    const input = screen.getByLabelText('Backup file (.tar.gz)') as HTMLInputElement;
    Object.defineProperty(input, 'files', { value: [file], configurable: true });
    await fireEvent.change(input);
  }

  beforeEach(async () => {
    resetDemo();
    sessionStorage.clear();
    valid = false;
    await backend.session.login('root', 'demo');
    await apply.refresh();
  });
  afterEach(() => cleanup());

  it('shows the detected device, ports and radios', async () => {
    mount();
    await screen.findByText('Orbo Demo AX3000');
    expect(valid).toBe(true);
    expect(screen.getByText('6 ports detected')).toBeTruthy();
    expect(screen.getByText('5 with a cable plugged in')).toBeTruthy();
    expect(screen.getByText('3 radios detected')).toBeTruthy();
    expect(screen.getByText(/NAS · 2.5 Gbps · you/)).toBeTruthy();
    expect(screen.getByText('This router is already set up.')).toBeTruthy();
  });

  it('warns on a device with less than 128 MB of memory (#403)', async () => {
    const info = backend.system.info;
    backend.system.info = async () => {
      const r = await info();
      return r.ok ? { ...r, data: { ...r.data, memory: { ...r.data.memory, total: 58 * 1024 * 1024 } } } : r;
    };
    try {
      mount();
      await screen.findByText('This device has too little memory for Orbo');
    } finally {
      backend.system.info = info;
    }
    cleanup();
    mount();
    await screen.findByText('Orbo Demo AX3000');
    expect(screen.queryByText('This device has too little memory for Orbo')).toBeNull();
  });

  it('explains files that cannot be restored', async () => {
    mount();
    await screen.findByText('Orbo Demo AX3000');
    await upload(gz(MAX_BYTES + 10), 'big.tar.gz');
    await screen.findByText('big.tar.gz cannot be restored.');
    expect(screen.getByText(/backups sent from the browser can be up to 36 KB/)).toBeTruthy();
    await upload(new Uint8Array([1, 2, 3]), 'notes.txt');
    await screen.findByText(/This is not a backup archive/);
  });

  it('restores a backup through safe apply: Keep finishes the setup', async () => {
    mock.demo.firstRun();
    mount();
    await screen.findByText('Orbo Demo AX3000');
    await upload(gz(4000));
    const keep = await screen.findByRole('button', { name: 'Keep changes' });
    expect(valid).toBe(false);
    expect(screen.getByText(/Restoring: dhcp, firewall/)).toBeTruthy();
    await fireEvent.click(keep);
    await screen.findByText('Backup restored.');
    const s = await backend.wizard.status();
    expect(s.ok && s.data.configured).toBe(true);
  });

  it('a revert goes back to the welcome with nothing staged', async () => {
    mount();
    await screen.findByText('Orbo Demo AX3000');
    await upload(gz(4000));
    await fireEvent.click(await screen.findByRole('button', { name: 'Revert now' }));
    await screen.findByText(/The backup was not kept/);
    await waitFor(() => expect(valid).toBe(true));
    const st = await backend.apply.status();
    expect(st.ok && st.data.state).toBe('idle');
  });
});
