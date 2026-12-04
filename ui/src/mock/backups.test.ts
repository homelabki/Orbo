// backups (#255): the mock `orbo.backup` follows router/ucode/orbo-backup.uc and
// router/lib/orbo/backup.uc: the seeded history, settings with secrets never returned, a copy before
// each apply, compare and restore through safe apply.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import type { BackupSettingsInput } from '../api/types';
import { createMockBackend, type MockBackend } from './backend';
import { diffConfig, HIDDEN, remoteOk } from './backups';
import { manualClock, type ManualClock } from './clock';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

const input = (remote: Partial<BackupSettingsInput['remote']> = {}): BackupSettingsInput => ({
  schedule: 'daily',
  day: 'sun',
  time: '02:00',
  before_apply: true,
  usb: true,
  local_max: 256,
  remote: { type: 'none', url: '', user: '', keep: 10, encrypt: false, ...remote },
});

describe('backups (orbo.backup)', () => {
  it('lists the seeded history on the USB drive, newest first', async () => {
    const s = unwrap(await b.backups.status());
    expect(s.where).toBe('usb');
    expect(s.backups.map((e) => e.reason)).toEqual(['apply', 'apply', 'scheduled']);
    expect(s.backups[0]!.label).toBe('Port forwarding');
    expect(s.settings.schedule).toBe('weekly');
    expect(s.next).toBeGreaterThan(clock.now() / 1000);
  });

  it('compares a copy with the current settings, secrets hidden', async () => {
    const [, wifi] = unwrap(await b.backups.status()).backups;
    const c = unwrap(await b.backups.compare(wifi!.id));
    expect(c.against).toBe('current');
    expect(c.configs.map((x) => x.config)).toEqual(['firewall', 'wireless']);
    const w = c.configs.find((x) => x.config === 'wireless')!;
    expect(w.changes).toContainEqual({
      section: 'guest_2g',
      type: 'wifi-iface',
      option: 'key',
      change: 'changed',
      before: HIDDEN,
      after: HIDDEN,
    });
  });

  it('restores a copy as one staged change set', async () => {
    const [newest] = unwrap(await b.backups.status()).backups;
    const r = unwrap(await b.backups.restore(newest!.id));
    expect(r.status.state).toBe('staged');
    const diff = unwrap(await b.apply.diff());
    expect(diff).toContainEqual(
      expect.objectContaining({ config: 'firewall', option: 'dest_port', label: 'Restore from backup' }),
    );
  });

  it('validates settings and never returns secrets', async () => {
    const bad = await b.backups.configure({ ...input({ type: 'webdav', url: 'ftp://x' }), time: '2:00' });
    expect(!bad.ok && bad.error.fields).toEqual({ time: 'bad-value', 'remote.url': 'bad-value' });
    const need = await b.backups.configure(input({ type: 'webdav', url: 'https://nas/dav', encrypt: true }));
    expect(!need.ok && need.error.fields).toEqual({ 'remote.passphrase': 'required' });
    const s = unwrap(
      await b.backups.configure(
        input({
          type: 'webdav',
          url: 'https://nas/dav',
          password: 'pw',
          encrypt: true,
          passphrase: 'long enough',
        }),
      ),
    );
    expect(s.settings.remote).toEqual({
      type: 'webdav',
      url: 'https://nas/dav',
      user: '',
      keep: 10,
      encrypt: true,
      password_set: true,
      passphrase_set: true,
    });
    expect(JSON.stringify(s)).not.toContain('long enough');
  });

  it('takes a copy before each apply, one now, and skips an unchanged one', async () => {
    unwrap(
      await b.apply.stage(
        [{ op: 'set', config: 'orbo', section: 'main', values: { theme: 'dark' } }],
        'Name',
      ),
    );
    unwrap(await b.apply.apply(60));
    expect(unwrap(await b.backups.status()).backups[0]).toMatchObject({
      reason: 'apply',
      label: 'Name',
      full: false,
    });
    unwrap(await b.apply.revert());

    const t = unwrap(await b.backups.take());
    expect(t.entry).toMatchObject({ reason: 'manual', full: true });
    expect(unwrap(await b.backups.take()).skipped).toBe('unchanged');
  });

  it('deletes a copy', async () => {
    const [newest] = unwrap(await b.backups.status()).backups;
    const s = unwrap(await b.backups.remove(newest!.id));
    expect(s.backups.find((e) => e.id === newest!.id)).toBeUndefined();
    expect((await b.backups.remove(newest!.id)).ok).toBe(false);
  });

  it('diffs anonymous sections by type and position', () => {
    const a = { cfg01: { '.type': 'rule', '.name': 'cfg01', '.anonymous': true, '.index': 0, name: 'a' } };
    const c = { cfg99: { '.type': 'rule', '.name': 'cfg99', '.anonymous': true, '.index': 0, name: 'b' } };
    expect(diffConfig(a, c)).toEqual([
      { section: '@rule[0]', type: 'rule', option: 'name', change: 'changed', before: 'a', after: 'b' },
    ]);
    expect(remoteOk('smb', '//nas/share/dir')).toBe(true);
    expect(remoteOk('sftp', 'sftp://me@nas:2222/b')).toBe(true);
    expect(remoteOk('webdav', "https://nas/x'y")).toBe(false);
  });
});
