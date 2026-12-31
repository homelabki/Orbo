// Device approval (#358): the mock `orbo.approval`, following router/lib/orbo/approval.uc. On or off comes
// from the running config; the approved list is made when it is turned on (every device of the demo home)
// and dropped when it is turned off.
import type { ApprovalStatus, ChangeOp, Client, UciConfig } from '../api/types';

export interface MockApproval {
  /** Approved MACs, upper case; absent while off. */
  approved?: string[];
}

export const enabled = (orbo: UciConfig | undefined) => orbo?.approval?.enabled === '1';

export function modeOf(cfg: Record<string, UciConfig | undefined>): ApprovalStatus['mode'] {
  const role = cfg.orbo?.mesh?.role;
  if (role === 'ap' || role === 'satellite' || role === 'switch') return 'ap';
  const relay = Object.values(cfg.network ?? {}).some((s) => s.proto === 'relay' && s.disabled !== '1');
  return relay ? 'bridge' : undefined;
}

/** What the sync does when the config changes: make the list when on, forget it when off. */
export function sync(st: MockApproval, on: boolean, known: () => Client[]): void {
  if (!on) delete st.approved;
  else st.approved ??= known().map((c) => c.mac);
}

export function status(st: MockApproval, cfg: Record<string, UciConfig | undefined>): ApprovalStatus {
  const mode = modeOf(cfg);
  const on = enabled(cfg.orbo);
  const active = on && !mode;
  return {
    supported: !mode,
    ...(mode ? { mode } : {}),
    enabled: on,
    active,
    ...(on && mode ? { reason: mode } : {}),
    approved: active ? (st.approved?.length ?? 0) : 0,
    networks: active ? ['lan', 'guest', 'iot'] : [],
  };
}

export const mark = <T extends Client>(c: T, st: MockApproval, active: boolean): T =>
  active && !st.approved?.includes(c.mac) ? { ...c, waiting: true } : c;

export function enableOps(orbo: UciConfig | undefined, on: boolean): ChangeOp[] {
  const values = { enabled: on ? '1' : '0' };
  return orbo?.approval
    ? [{ op: 'set', config: 'orbo', section: 'approval', values }]
    : [{ op: 'add', config: 'orbo', type: 'approval', name: 'approval', values }];
}
