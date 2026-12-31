// cable health (#393): the demo's usual port speeds, answered like `orbo.ports health`. The cable of the
// Smart-home hub (port 5) is damaged: it links at 100 Mbps, it used to at 1 Gbps. On the demo switch (#401) it
// is the living-room TV's, on port 6.
import type { CableHealth, PortInfo } from '../api/types';

/** Usual speed per device, Mbit/s. */
export type MockCables = Record<string, number>;

export const demoCables = (ports: PortInfo[]): MockCables =>
  ports.some((p) => p.device === 'wan')
    ? { wan: 1000, lan1: 1000, lan2: 2500, lan3: 1000, lan4: 1000 }
    : {
        ...Object.fromEntries(ports.flatMap((p) => (p.speed ? [[p.device, p.speed]] : []))),
        lan6: 1000,
      };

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
