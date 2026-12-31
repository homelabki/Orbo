import { describe, expect, it } from 'vitest';
import type { CableHealth } from '$api';
import { createMockBackend } from '../../mock/backend';
import { issuesOf } from './cables';

describe('cable health (#393)', () => {
  it('puts a loop first, then the cables, then ports on standby', async () => {
    const b = createMockBackend();
    await b.session.login('root', 'demo');
    const ports = await b.ports.list();
    if (!ports.ok) throw new Error('ports');
    const h: CableHealth = {
      checked: true,
      ports: [
        { device: 'lan2', usual: 2500, paused: true },
        { device: 'lan3', usual: 1000, slow: { speed: 100, usual: 1000 }, errors: 420 },
      ],
      loop: { devices: ['lan1', 'lan2'] },
    };
    const issues = issuesOf(h, ports.data);
    expect(issues.map((i) => i.id)).toEqual(['loop', 'lan3-slow', 'lan3-errors', 'lan2-paused']);
    expect(issues[0]!.text).toContain('on ports 2, 3.');
    expect(issues[1]!.title).toBe('Port 4 is slower than usual: 100 Mbps instead of 1 Gbps.');
    expect(issues[2]!.text).toContain('420 errors');
    expect(issuesOf({ ...h, ports: [], loop: { devices: ['lan3'] } }, ports.data)[0]!.text).toContain(
      'on port 4.',
    );
  });

  it('demo: the slow port, then its speed is normal', async () => {
    const b = createMockBackend();
    await b.session.login('root', 'demo');
    const h = await b.ports.health();
    expect(h.ok && h.data.ports.filter((p) => p.slow).map((p) => p.device)).toEqual(['lan4']);
    const r = await b.ports.resetHealth('lan4', 'speed');
    expect(r.ok && r.data.ports.find((p) => p.device === 'lan4')).toEqual({ device: 'lan4', usual: 100 });
    expect((await b.ports.resetHealth('nope', 'speed')).ok).toBe(false);
  });
});
