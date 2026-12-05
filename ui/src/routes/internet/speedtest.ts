// Speed test on the Internet page (#309): one row per line the router can test (the uplinks with a
// default route), in the page's uplink order, with that line's last result.
import type { SpeedtestResult, SpeedtestSettings } from '$api';

export interface SpeedRow {
  iface: string;
  primary: boolean;
  /** The router can test it: the main line, or any line with mwan3. */
  allowed: boolean;
  last?: SpeedtestResult;
}

/** `history` newest first; `order` the uplinks as the page shows them. */
export function speedRows(
  settings: SpeedtestSettings | undefined,
  history: SpeedtestResult[],
  order: string[],
): SpeedRow[] {
  const rank = (iface: string) => {
    const i = order.indexOf(iface);
    return i < 0 ? order.length : i;
  };
  return (settings?.lines ?? [])
    .map((l) => ({
      iface: l.iface,
      primary: l.primary,
      allowed: l.primary || settings!.mwan3,
      last: history.find((r) => r.iface === l.iface),
    }))
    .sort((a, b) => rank(a.iface) - rank(b.iface));
}
