/**
 * The Orbo version baked into the UI at build time (vite.config.ts, #200). Pure, so it is tested
 * without the file system. First match wins:
 *   1. `env`: ORBO_VERSION, when set and not empty;
 *   2. `makefile`: PKG_VERSION from package/orbo/Makefile, the release version
 *      (scripts/release-prepare.sh sets it, the release workflow checks it against the tag);
 *   3. `packageJson`: ui/package.json's version (0.0.0);
 *   4. "0.0.0".
 */
export function buildVersion(env?: string, makefile?: string, packageJson?: string): string {
  const fromEnv = env?.trim();
  if (fromEnv) return fromEnv;
  const fromMakefile = makefile?.match(/^PKG_VERSION:=[ \t]*(\S+)[ \t]*$/m)?.[1];
  if (fromMakefile) return fromMakefile;
  if (packageJson) {
    try {
      const v = (JSON.parse(packageJson) as { version?: unknown }).version;
      if (typeof v === 'string' && v) return v;
    } catch {
      // fall through
    }
  }
  return '0.0.0';
}
