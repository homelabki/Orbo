// UCI sections as they read in /etc/config, for the screens' "Advanced details" panels (one copy for
// Clients, Internet, LAN, Wi-Fi, Firewall, DNS and Parental controls).
import type { UciSection } from '$api';

/** A value in single quotes, as `uci export` writes it. */
const quote = (v: string) => `'${v.replace(/'/g, `'\\''`)}'`;

export interface UciTextOptions {
  /** Before each option line: a tab, as `uci export` prints it, by default. */
  indent?: string;
  /** Options shown as dots (passwords, keys). */
  secret?: ReadonlySet<string>;
}

/** Sections (missing ones skipped) as /etc/config text, a blank line between sections. */
export function uciText(sections: (UciSection | undefined)[], opts: UciTextOptions = {}): string {
  const { indent = '\t', secret } = opts;
  return sections
    .filter((s): s is UciSection => !!s)
    .map((s) => {
      const head = `config ${s['.type']}${s['.anonymous'] ? '' : ` ${quote(s['.name'])}`}`;
      const lines = Object.entries(s)
        .filter(([k]) => !k.startsWith('.'))
        .flatMap(([k, v]) =>
          Array.isArray(v)
            ? v.map((x) => `${indent}list ${k} ${quote(secret?.has(k) ? '••••••••' : String(x))}`)
            : [`${indent}option ${k} ${quote(secret?.has(k) ? '••••••••' : String(v))}`],
        );
      return [head, ...lines].join('\n');
    })
    .join('\n\n');
}
