// Several UCI configs read at once for a screen (#307: one copy instead of one per screen, for the UI
// budget). A config in `skip` (missing package) is left out, unless it is the screen's `required` one.
import { backend, ok, type ApiErrorKind, type Result, type UciConfig } from '$api';

// `C` is the screen's own view of the result (which configs it reads); the one cast is here.
export async function readConfigs<C extends Partial<Record<string, UciConfig>> = Record<string, UciConfig>>(
  names: readonly string[],
  required?: string,
  skip: ApiErrorKind[] = ['not-found'],
): Promise<Result<C>> {
  const rs = await Promise.all(names.map((c) => backend.uci.get(c)));
  const out: Record<string, UciConfig> = {};
  for (const [i, r] of rs.entries()) {
    if (r.ok) out[names[i]!] = r.data;
    else if (!skip.includes(r.error.kind) || names[i] === required) return r;
  }
  return ok(out as C);
}
