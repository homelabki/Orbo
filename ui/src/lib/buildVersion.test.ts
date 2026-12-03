import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
import { buildVersion } from './buildVersion';
import { VERSION } from './version';

const makefile = 'PKG_NAME:=orbo\nPKG_VERSION:=1.0.1\nPKG_RELEASE:=1\n';
const pkg = '{"name":"orbo-ui","version":"0.0.0"}';

describe('buildVersion (#200)', () => {
  it('prefers ORBO_VERSION', () => {
    expect(buildVersion('2.3.4', makefile, pkg)).toBe('2.3.4');
  });

  it('ignores an empty ORBO_VERSION', () => {
    expect(buildVersion('', makefile, pkg)).toBe('1.0.1');
    expect(buildVersion('  ', makefile, pkg)).toBe('1.0.1');
  });

  it('reads PKG_VERSION from the package Makefile', () => {
    expect(buildVersion(undefined, makefile, pkg)).toBe('1.0.1');
  });

  it('falls back to package.json, then 0.0.0', () => {
    expect(buildVersion(undefined, undefined, pkg)).toBe('0.0.0');
    expect(buildVersion(undefined, 'PKG_NAME:=orbo\n', '{"version":"0.9.0"}')).toBe('0.9.0');
    expect(buildVersion(undefined, undefined, 'not json')).toBe('0.0.0');
    expect(buildVersion()).toBe('0.0.0');
  });

  it('bakes the release version from package/orbo/Makefile into the UI', () => {
    const real = readFileSync(resolve(process.cwd(), '../package/orbo/Makefile'), 'utf8');
    const expected = real.match(/^PKG_VERSION:=(\S+)$/m)?.[1];
    expect(expected).toBeTruthy();
    expect(expected).not.toBe('0.0.0');
    if (!process.env.ORBO_VERSION) expect(VERSION).toBe(expected);
  });
});
