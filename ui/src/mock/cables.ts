// cable health (#393): the demo's usual port speeds, answered like `orbo.ports health`. The cable of the
// Smart-home hub (port 5) is damaged: it links at 100 Mbps, it used to at 1 Gbps.
import type { CableHealth, PortInfo } from '../api/types';

/** Usual speed per device, Mbit/s. */
export type MockCables = Record<string, number>;

export const demoCables = (): MockCables => ({ wan: 1000, lan1: 1000, lan2: 2500, lan3: 1000, lan4: 1000 });

export function view(st: MockCables, ports: PortInfo[]): CableHealth {
  return {
    checked: true,
    ports: ports.map((p) => {
      const usual = st[p.device] ?? null;
      return {
        device: p.device,
        usual,
        ...(usual && p.speed && p.speed < usual ? { slow: { speed: p.speed, usual } } : {}),
      };
    }),
    loop: null,
  };
}
