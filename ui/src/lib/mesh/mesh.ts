// mesh (#250): what the Wi-Fi screen, the Internet screen and the setup wizard share about satellites.
// Pure (no runes, no backend).
import type { MeshRadio, MeshSatellitePlan, MeshStatus } from '$api';

/** A pairing code as the main router shows it (checked for real by the router). */
export const CODE_RE = /^ORBO1-[A-Za-z0-9_-]{40,1024}$/;

export const isCode = (s: string) => CODE_RE.test(s.trim());

/** Field error of a satellite plan before the router sees it: `{ field: code }`. */
export function satelliteErrors(v: MeshSatellitePlan | undefined): Record<string, string> {
  if (!v) return { 'internet.satellite': 'required' };
  if (!v.code.trim()) return { 'internet.satellite.code': 'required' };
  if (!isCode(v.code)) return { 'internet.satellite.code': 'bad-value' };
  return {};
}

/** Why a radio cannot host the backhaul, or null: `band` (6 GHz), `driver`, `driver-ap`. */
export function radioBlocker(r: MeshRadio): 'band' | 'driver' | 'driver-ap' | null {
  if (r.band !== '2g' && r.band !== '5g') return 'band';
  if (r.mesh === false) return 'driver';
  if (r.mesh_ap === false) return 'driver-ap';
  return null;
}

/** The radio to suggest: 5 GHz when it can, else 2.4 GHz. */
export function suggestedRadio(s: MeshStatus): string | undefined {
  const ok = s.radios.filter((r) => !radioBlocker(r));
  return (ok.find((r) => r.band === '5g') ?? ok[0])?.radio;
}

/** What a pairing code says, or undefined. The router checks it. */
function readCode(code: string): Record<string, unknown> | undefined {
  if (!isCode(code)) return undefined;
  try {
    const raw = atob(code.trim().slice(6).replace(/-/g, '+').replace(/_/g, '/'));
    const p = JSON.parse(new TextDecoder().decode(Uint8Array.from(raw, (ch) => ch.charCodeAt(0)))) as unknown;
    return p && typeof p === 'object' ? (p as Record<string, unknown>) : undefined;
  } catch {
    return undefined;
  }
}

/** The main router's name in a pairing code (`h`), or undefined. */
export function mainOfCode(code: string): string | undefined {
  const h = readCode(code)?.h;
  return typeof h === 'string' ? h : undefined;
}

/** The main router's mesh link carries Guest or Smart home (`m`, #367): the satellite needs `vxlan` too. */
export const carriesSide = (v: MeshSatellitePlan): boolean =>
  v.backhaul === 'wireless' && !!readCode(v.code)?.m;
