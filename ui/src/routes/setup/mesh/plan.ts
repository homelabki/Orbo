// Logic of the Join a mesh step (#29, W4c): the pairing code as typed or pasted, the ticket's countdown, and
// what the page shows about a pairing after a reload (kept next to the draft, matched by ticket).
import type { MeshJoin } from '$api';

/** The main router cancels a code after 5 wrong tries (`orbo.mesh`). */
export const MAX_TRIES = 5;
/** A ticket is valid 10 minutes from the pairing. */
export const TICKET_MS = 600_000;
const KEY = 'orbo.setup.meshJoin';

/** What the page shows about a pairing: the `MeshJoin` plus when its ticket stops working (browser clock). */
export interface JoinInfo extends Omit<MeshJoin, 'expires'> {
  deadline: number;
}

/** The digits of what was typed or pasted ("482 913", "Code: 482-913"), at most 6. */
export const digitsOf = (raw: string): string => raw.replace(/\D/g, '').slice(0, 6);

/** "482913" → "482 913", as the main router shows it. */
export const formatCode = (digits: string): string =>
  digits.length > 3 ? `${digits.slice(0, 3)} ${digits.slice(3)}` : digits;

/** Milliseconds left → "9:05". */
export function formatLeft(ms: number): string {
  const s = Math.max(0, Math.ceil(ms / 1000));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}

export function saveJoin(info: JoinInfo): void {
  try {
    sessionStorage.setItem(KEY, JSON.stringify(info));
  } catch {
    // Storage blocked: after a reload the user pairs again.
  }
}

/** The saved pairing of `ticket`, if it is the one in the draft. */
export function readJoin(ticket: string): JoinInfo | null {
  try {
    const v = JSON.parse(sessionStorage.getItem(KEY) ?? 'null') as JoinInfo | null;
    return v && v.ticket === ticket && typeof v.deadline === 'number' ? v : null;
  } catch {
    return null;
  }
}
