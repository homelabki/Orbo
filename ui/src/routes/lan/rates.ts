// Traffic per port of a switch (#401), from the counters of two `ports.list` readings.
import type { PortInfo } from '$api';

/** bit/s as the plugged device sees it: `down` is what the port sends to it. */
export interface PortRate {
  down: number;
  up: number;
}
export interface PortReading {
  /** ms */
  at: number;
  bytes: Map<string, [rx: number, tx: number]>;
}

export const reading = (ports: PortInfo[], at: number): PortReading => ({
  at,
  bytes: new Map(
    ports.flatMap((p) =>
      p.rx_bytes === undefined || p.tx_bytes === undefined
        ? []
        : [[p.device, [p.rx_bytes, p.tx_bytes]] as [string, [number, number]]],
    ),
  ),
});

/** The rate of each port between two readings; a port whose counters went back (a restart) has none. */
export function portRates(a: PortReading, b: PortReading): Record<string, PortRate> {
  const s = (b.at - a.at) / 1000;
  const out: Record<string, PortRate> = {};
  if (s <= 0) return out;
  for (const [d, [rx, tx]] of b.bytes) {
    const was = a.bytes.get(d);
    if (was && rx >= was[0] && tx >= was[1])
      out[d] = { down: ((tx - was[1]) * 8) / s, up: ((rx - was[0]) * 8) / s };
  }
  return out;
}
