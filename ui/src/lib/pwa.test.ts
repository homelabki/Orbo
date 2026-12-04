import { describe, expect, it, vi } from 'vitest';
import { registerWorker } from './pwa';

describe('registerWorker (#256)', () => {
  const sw = () => ({ register: vi.fn(() => Promise.resolve()) });

  it('registers /sw.js for the whole UI on HTTPS', () => {
    const serviceWorker = sw();
    expect(registerWorker({ protocol: 'https:', serviceWorker }, true)).toBe(true);
    expect(serviceWorker.register).toHaveBeenCalledWith('/sw.js', { scope: '/' });
  });

  it('never on plain HTTP, in the demo or dev, or without service workers', () => {
    const serviceWorker = sw();
    expect(registerWorker({ protocol: 'http:', serviceWorker }, true)).toBe(false);
    expect(registerWorker({ protocol: 'https:', serviceWorker }, false)).toBe(false);
    expect(registerWorker({ protocol: 'https:' }, true)).toBe(false);
    expect(serviceWorker.register).not.toHaveBeenCalled();
  });

  it('a refused registration (untrusted certificate) is swallowed', async () => {
    const serviceWorker = {
      register: vi.fn(() => Promise.reject(new DOMException('cert', 'SecurityError'))),
    };
    expect(registerWorker({ protocol: 'https:', serviceWorker }, true)).toBe(true);
    await Promise.resolve();
  });
});
