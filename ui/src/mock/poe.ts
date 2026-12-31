// PoE (#402): `orbo.poe` in the demo switch, following router/lib/orbo/poe.uc (unit-tested there).
import type { ChangeOp, PoePort, PoeStatus, UciConfig } from '../api/types';
import { POE_WATTS } from './fixtures/switch';

/** Seconds: without power, then until the device takes power again. */
const OFF = 10;
const BACK = 14;

export const section = (cfg: UciConfig | undefined, port: string) =>
  Object.values(cfg ?? {}).find((s) => s['.type'] === 'port' && s.name === port);

/** `cfg`: with what is staged, `running`: what the ports follow. */
export function status(
  cfg: UciConfig | undefined,
  running: UciConfig | undefined,
  restarted: Record<string, number>,
  t: number,
): PoeStatus {
  const ports: Record<string, PoePort> = {};
  for (const s of Object.values(running ?? {})) {
    if (s['.type'] !== 'port') continue;
    const name = String(s.name);
    const ago = (t - (restarted[name] ?? -1e12)) / 1000;
    const takes = POE_WATTS[name];
    const state =
      s.enable !== '1' || ago < OFF ? 'off' : takes === undefined || ago < BACK ? 'searching' : 'on';
    ports[name] = {
      enabled: section(cfg, name)?.enable === '1',
      state,
      watts: state === 'on' ? takes! : 0,
      ...(ago < BACK ? { restarting: true } : {}),
    };
  }
  if (!Object.keys(ports).length) return { available: false };
  const budget = Number(Object.values(running!).find((s) => s['.type'] === 'global')?.budget);
  const used = Object.values(ports).reduce((n, p) => n + (p.watts ?? 0), 0);
  return { available: true, ports, used: Math.round(used * 10) / 10, ...(budget > 0 ? { budget } : {}) };
}

export function enableOps(cfg: UciConfig | undefined, port: string, on: boolean): ChangeOp[] {
  const s = section(cfg, port);
  const enable = on ? '1' : '0';
  return !s || s.enable === enable
    ? []
    : [{ op: 'set', config: 'poe', section: s['.name'], values: { enable } }];
}
