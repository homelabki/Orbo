<!--
  @component
  USB & sharing (#77): the USB drives the router sees (`orbo.storage`: size, free space, Eject, Mount
  drives), file sharing over SMB (ksmbd, one share per drive, read only or not, open to the LAN or asking for a password, #170) and the DLNA media
  server (minidlna, whole drives or chosen folders, #171). Shares and the media server are UCI (`ksmbd`, `minidlna`) staged through safe apply;
  each optional package shows its install card when missing. Shares stay LAN-only: nothing here touches
  the firewall.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, ok, type ChangeOp, type Result, type StorageDrive, type UciConfig } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { ntHash } from './nthash';
  import {
    accessOps,
    addresses,
    bytes,
    dlnaDirOps,
    dlnaFoldersOf,
    dlnaFoldersOps,
    dlnaOf,
    dlnaToggleOps,
    domainOf,
    driveName,
    fsName,
    hostnameOf,
    MIN_PASSWORD,
    orphanShares,
    readOnlyOps,
    removeUserOps,
    shareOf,
    shareOps,
    shareUsersOps,
    smbShares,
    smbUsers,
    under,
    unshareOps,
    usedPct,
    userOps,
    USER_NAME,
    type SmbShare,
    type SmbUser,
  } from './model';

  // ksmbd and minidlna are absent until their packages are installed.
  const CONFIGS = ['ksmbd', 'minidlna', 'system', 'dhcp'];
  type Configs = Record<string, UciConfig>;

  async function loadConfigs(): Promise<Result<Configs>> {
    const rs = await Promise.all(CONFIGS.map((c) => backend.uci.get(c)));
    const out: Configs = {};
    for (const [i, r] of rs.entries()) {
      if (r.ok) out[CONFIGS[i]!] = r.data;
      else if (r.error.kind !== 'not-found') return r;
    }
    return ok(out);
  }

  const status = resource(() => backend.storage.status(), { poll: 15_000 });
  const cfg = resource(loadConfigs);

  // Read again after each safe-apply step (ksmbd and minidlna reload on apply) and after an install.
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const i = features.installs;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}:${i.storage?.phase}:${i.smb?.phase}:${i.dlna?.phase}`;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void cfg.reload();
        void status.reload();
      }
      seen = k;
    });
  });

  const st = $derived(status.data);
  const drives = $derived(st?.drives ?? []);
  const mounted = $derived(drives.filter((d) => d.mount));
  const shares = $derived(smbShares(cfg.data?.ksmbd));
  const orphans = $derived(orphanShares(drives, shares));
  const users = $derived(smbUsers(cfg.data?.ksmbd));
  const dlna = $derived(dlnaOf(cfg.data?.minidlna));
  const host = $derived(hostnameOf(cfg.data?.system));
  const domain = $derived(domainOf(cfg.data?.dhcp));
  /** Mount points of the connected drives that are shared. */
  const sharedPaths = $derived(mounted.filter((d) => shareOf(d, shares)).map((d) => d.mount!));
  const needsMount = $derived(!!st && (!st.automount || drives.some((d) => !d.mount)));

  let busy = $state(false);
  let failure = $state<{ card: 'drives' | 'smb' | 'dlna'; text: string } | null>(null);

  async function stage(card: 'smb' | 'dlna', ops: ChangeOp[], label: string): Promise<boolean> {
    if (!ops.length) return true;
    busy = true;
    failure = null;
    const r = await apply.stage(ops, label);
    busy = false;
    if (r.ok) {
      void cfg.reload();
      return true;
    }
    const d = describeError(r.error);
    failure = {
      card,
      text: r.error.kind === 'conflict' ? t('apply.conflict.stage') : `${d.reason} ${d.fix}`,
    };
    return false;
  }

  async function setShared(e: Event, d: StorageDrive) {
    const input = e.currentTarget as HTMLInputElement;
    const s = shareOf(d, shares);
    const ops = input.checked ? shareOps(d, cfg.data?.ksmbd) : s ? unshareOps(s, cfg.data?.minidlna) : [];
    if (!(await stage('smb', ops, t('storage.smb.label', { name: driveName(d) })))) input.checked = !!s;
  }

  async function setReadOnly(e: Event, s: SmbShare) {
    const input = e.currentTarget as HTMLInputElement;
    if (!(await stage('smb', readOnlyOps(s, input.checked), t('storage.smb.label', { name: s.name }))))
      input.checked = s.readOnly;
  }

  const removeShare = (s: SmbShare) =>
    stage('smb', unshareOps(s, cfg.data?.minidlna), t('storage.smb.label', { name: s.name }));

  async function setDlna(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    if (!dlna) return;
    if (
      !(await stage('dlna', dlnaToggleOps(dlna, input.checked, sharedPaths, host), t('storage.dlna.label')))
    )
      input.checked = dlna.enabled;
  }

  async function setDir(e: Event, path: string) {
    const input = e.currentTarget as HTMLInputElement;
    if (!dlna) return;
    if (!(await stage('dlna', dlnaDirOps(dlna, path, input.checked), t('storage.dlna.label'))))
      input.checked = dlna.dirs.some((p) => under(p, path));
  }

  /* SMB users (#170) */
  let userName = $state('');
  let userPass = $state('');
  let userErr = $state<{ name?: string; pass?: string }>({});

  async function saveUser(e: Event) {
    e.preventDefault();
    const name = userName.trim();
    userErr = {
      name: USER_NAME.test(name) ? undefined : t('storage.users.nameError'),
      pass: userPass.length >= MIN_PASSWORD ? undefined : t('storage.users.passError', { n: MIN_PASSWORD }),
    };
    if (userErr.name || userErr.pass) return;
    if (
      await stage('smb', userOps(name, ntHash(userPass), cfg.data?.ksmbd), t('storage.users.label', { name }))
    ) {
      userName = '';
      userPass = '';
    }
  }

  const removeUser = (u: SmbUser) =>
    stage('smb', removeUserOps(u, cfg.data?.ksmbd), t('storage.users.label', { name: u.name }));

  async function setAsk(e: Event, s: SmbShare) {
    const input = e.currentTarget as HTMLInputElement;
    if (!(await stage('smb', accessOps(s, !input.checked), t('storage.smb.label', { name: s.name }))))
      input.checked = !s.guest;
  }

  async function setShareUser(e: Event, s: SmbShare, name: string) {
    const input = e.currentTarget as HTMLInputElement;
    const cur = s.users.length ? s.users : users.map((u) => u.name);
    const next = input.checked ? [...cur, name] : cur.filter((n) => n !== name);
    // Every user ticked is the same as no list; nobody ticked is not allowed.
    const list = users.every((u) => next.includes(u.name)) ? [] : next;
    if (
      !next.length ||
      !(await stage('smb', shareUsersOps(s, list), t('storage.smb.label', { name: s.name })))
    )
      input.checked = !input.checked;
  }

  /* DLNA folders (#171) */
  let picking = $state<{ mount: string; folders: string[] | null; chosen: string[]; error?: string } | null>(
    null,
  );

  async function pickFolders(mount: string) {
    if (picking?.mount === mount) {
      picking = null;
      return;
    }
    picking = { mount, folders: null, chosen: dlna ? dlnaFoldersOf(dlna, mount) : [] };
    const r = await backend.storage.folders(mount);
    if (picking?.mount !== mount) return;
    if (r.ok) picking.folders = r.data.folders.map((f) => `${r.data.path}/${f}`);
    else picking.error = describeError(r.error).reason;
  }

  async function saveFolders() {
    if (!dlna || !picking) return;
    if (await stage('dlna', dlnaFoldersOps(dlna, picking.mount, picking.chosen), t('storage.dlna.label')))
      picking = null;
  }

  async function eject(d: StorageDrive) {
    busy = true;
    failure = null;
    const r = await backend.storage.eject(d.device);
    busy = false;
    if (!r.ok) {
      const de = describeError(r.error);
      failure = {
        card: 'drives',
        text:
          r.error.fields?.device === 'in-use'
            ? t('storage.drives.inUse', { name: driveName(d) })
            : `${de.reason} ${de.fix}`,
      };
      return;
    }
    status.data = r.data;
    toast({ title: t('storage.drives.ejected', { name: driveName(d) }), tone: 'success' });
  }

  async function mountAll() {
    busy = true;
    failure = null;
    const r = await backend.storage.mount();
    busy = false;
    if (!r.ok) {
      const de = describeError(r.error);
      failure = { card: 'drives', text: `${de.reason} ${de.fix}` };
      return;
    }
    status.data = r.data;
    toast({ title: t('storage.drives.mounted'), tone: 'success' });
  }

  const headline = $derived(
    drives.length === 0
      ? t('storage.head.none')
      : drives.length === 1
        ? t('storage.head.one')
        : t('storage.head.many', { count: drives.length }),
  );
</script>

{#if !st && status.status === 'loading'}
  <LoadingSkeleton shape="grid" count={2} what={t('storage.what')} />
{:else if !st}
  {#if status.error}
    <ErrorBanner
      error={status.error}
      what={t('storage.what')}
      reassure
      at={status.failedAt}
      retrying={status.refreshing}
      onRetry={status.reload}
    />
  {/if}
{:else}
  <div class="head">
    <span class="ico"><Icon name="storage" size={22} /></span>
    <div class="head-text">
      <h2 class="title">{headline}</h2>
      <span class="muted small">
        {sharedPaths.length
          ? t('storage.head.shared', { count: sharedPaths.length })
          : t('storage.head.sharedNone')}
      </span>
    </div>
  </div>

  <div class="grid">
    <div class="wide">
      <FeatureGate feature="storage">
        <Card
          title={t('storage.drives.title')}
          meta={drives.length === 1
            ? t('storage.drives.metaOne')
            : t('storage.drives.meta', { count: drives.length })}
        >
          {#snippet action()}
            {#if needsMount}
              <Button size="sm" icon="refresh" onclick={mountAll} disabled={busy}>
                {t('storage.drives.mount')}
              </Button>
            {/if}
          {/snippet}
          {#if !st.automount}
            <Banner tone="info" flat>{t('storage.drives.automountOff')}</Banner>
          {/if}
          {#if drives.length}
            <ul class="drives" aria-label={t('storage.drives.list')}>
              {#each drives as d (d.device)}
                <li>
                  <span class="drive-ico"><Icon name="storage" size={20} /></span>
                  <div class="drive">
                    <div class="drive-head">
                      <strong>{driveName(d)}</strong>
                      <Badge tone="neutral" dot={false}>
                        {fsName(d.fs) ?? t('storage.drives.unknownFs')}
                      </Badge>
                      {#if d.usb}<Badge tone="neutral" dot={false}>{t('storage.drives.usb')}</Badge>{/if}
                      {#if !d.mount}<Badge tone="warning">{t('storage.drives.notMounted')}</Badge>{/if}
                    </div>
                    {#if d.mount && d.size}
                      <Meter value={usedPct(d)} label={t('storage.drives.used', { name: driveName(d) })} />
                      <span class="muted small num">
                        {t('storage.drives.free', { free: bytes(d.free ?? 0), size: bytes(d.size) })}
                        · <span class="mono">{d.mount}</span>
                      </span>
                    {:else}
                      <span class="muted small num">
                        {d.size ? bytes(d.size) : ''}
                        {t('storage.drives.unmountedText')}
                      </span>
                    {/if}
                  </div>
                  {#if d.mount}
                    <Button
                      size="sm"
                      onclick={() => eject(d)}
                      disabled={busy}
                      aria-label={t('storage.drives.ejectLabel', { name: driveName(d) })}
                    >
                      {t('storage.drives.eject')}
                    </Button>
                  {/if}
                </li>
              {/each}
            </ul>
          {:else}
            <EmptyState
              icon="storage"
              title={t('storage.drives.empty')}
              body={t('storage.drives.emptyText')}
            />
          {/if}
          {#if failure?.card === 'drives'}
            <Banner tone="danger" flat>{failure.text}</Banner>
          {/if}
        </Card>
      </FeatureGate>
    </div>

    <div class="narrow" id="smb" tabindex="-1">
      <FeatureGate feature="smb">
        <Card
          title={t('storage.smb.title')}
          meta={sharedPaths.length
            ? t('storage.smb.meta', { count: sharedPaths.length })
            : t('storage.smb.metaOff')}
        >
          {#if !st.smb.running && shares.length}
            <Banner tone="warning" flat>{t('storage.smb.notRunning')}</Banner>
          {/if}
          {#if mounted.length}
            {#each mounted as d (d.device)}
              {@const s = shareOf(d, shares)}
              {@const a = s ? addresses(host, domain, s.name) : null}
              <div class="share" role="group" aria-label={driveName(d)}>
                <strong>{driveName(d)}</strong>
                <Toggle
                  label={t('storage.smb.share')}
                  description={t('storage.smb.shareText')}
                  checked={!!s}
                  disabled={busy || !cfg.data}
                  onchange={(e) => setShared(e, d)}
                />
                {#if s && a}
                  <Toggle
                    label={t('storage.smb.readOnly')}
                    description={t('storage.smb.readOnlyText')}
                    checked={s.readOnly}
                    disabled={busy}
                    onchange={(e) => setReadOnly(e, s)}
                  />
                  <Toggle
                    label={t('storage.smb.ask')}
                    description={users.length ? t('storage.smb.askText') : t('storage.smb.askNoUser')}
                    checked={!s.guest}
                    disabled={busy || (s.guest && !users.length)}
                    onchange={(e) => setAsk(e, s)}
                  />
                  {#if !s.guest && users.length > 1}
                    <fieldset class="who">
                      <legend class="muted small">{t('storage.smb.who')}</legend>
                      {#each users as u (u.section)}
                        <label class="check">
                          <input
                            type="checkbox"
                            checked={!s.users.length || s.users.includes(u.name)}
                            disabled={busy}
                            onchange={(e) => setShareUser(e, s, u.name)}
                          />
                          {u.name}
                        </label>
                      {/each}
                    </fieldset>
                  {/if}
                  <dl class="addr">
                    <dt>{t('storage.smb.windows')}</dt>
                    <dd>
                      <code>{a.windows}</code>
                    </dd>
                    <dt>{t('storage.smb.mac')}</dt>
                    <dd>
                      <code>{a.smb}</code>
                    </dd>
                  </dl>
                {/if}
              </div>
            {/each}
          {:else}
            <p class="muted small">{t('storage.smb.noDrive')}</p>
          {/if}
          {#if orphans.length}
            <ul class="orphans" aria-label={t('storage.smb.orphans')}>
              {#each orphans as s (s.section)}
                <li>
                  <div class="orphan">
                    <strong>{s.name}</strong>
                    <span class="muted tiny mono">{s.path}</span>
                  </div>
                  <Badge tone="warning">{t('storage.smb.notConnected')}</Badge>
                  <Button
                    size="sm"
                    variant="danger-quiet"
                    onclick={() => removeShare(s)}
                    disabled={busy}
                    aria-label={t('storage.smb.removeLabel', { name: s.name })}
                  >
                    {t('storage.smb.remove')}
                  </Button>
                </li>
              {/each}
            </ul>
          {/if}
          <div class="users" role="group" aria-labelledby="smb-users">
            <strong id="smb-users">{t('storage.users.title')}</strong>
            {#if users.length}
              <ul class="orphans">
                {#each users as u (u.section)}
                  <li>
                    <span class="orphan mono">{u.name}</span>
                    <Button
                      size="sm"
                      variant="danger-quiet"
                      onclick={() => removeUser(u)}
                      disabled={busy}
                      aria-label={t('storage.users.removeLabel', { name: u.name })}
                    >
                      {t('storage.smb.remove')}
                    </Button>
                  </li>
                {/each}
              </ul>
            {:else}
              <p class="muted small">{t('storage.users.none')}</p>
            {/if}
            <form class="user-form" onsubmit={saveUser}>
              <TextField
                label={t('storage.users.name')}
                bind:value={userName}
                error={userErr.name}
                autocomplete="off"
                spellcheck="false"
              />
              <TextField
                label={t('storage.users.password')}
                type="password"
                bind:value={userPass}
                error={userErr.pass}
                hint={t('storage.users.passHint')}
                autocomplete="new-password"
              />
              <Button type="submit" size="sm" disabled={busy || !cfg.data}>{t('storage.users.save')}</Button>
            </form>
          </div>
          <p class="muted tiny">{t('storage.smb.guest')}</p>
          {#if failure?.card === 'smb'}
            <Banner tone="danger" title={t('storage.saveFailed')} flat>{failure.text}</Banner>
          {/if}
        </Card>
      </FeatureGate>
    </div>

    <div class="wide">
      <FeatureGate feature="dlna">
        <Card
          title={t('storage.dlna.title')}
          meta={dlna?.enabled ? t('storage.dlna.metaOn') : t('storage.dlna.metaOff')}
        >
          <Toggle
            label={t('storage.dlna.toggle')}
            description={t('storage.dlna.toggleText', { name: host })}
            checked={!!dlna?.enabled}
            disabled={busy || !dlna || (!dlna.enabled && !sharedPaths.length)}
            onchange={setDlna}
          />
          {#if dlna?.enabled && !st.dlna.running}
            <Banner tone="warning" flat>{t('storage.dlna.notRunning')}</Banner>
          {/if}
          {#if !sharedPaths.length}
            <p class="muted small">{t('storage.dlna.noShare')}</p>
          {:else if dlna?.enabled}
            <div class="dirs" role="group" aria-label={t('storage.dlna.dirs')}>
              <span class="muted small">{t('storage.dlna.dirs')}</span>
              {#each mounted.filter((d) => shareOf(d, shares)) as d (d.device)}
                {@const m = d.mount!}
                {@const on = dlna.dirs.some((p) => under(p, m))}
                {@const chosen = dlnaFoldersOf(dlna, m)}
                <Toggle
                  label={driveName(d)}
                  description={on && chosen.length
                    ? t('storage.dlna.some', { names: chosen.map((p) => p.slice(m.length + 1)).join(', ') })
                    : m}
                  checked={on}
                  disabled={busy}
                  onchange={(e) => setDir(e, m)}
                />
                {#if on}
                  <Button
                    size="sm"
                    variant="ghost"
                    onclick={() => pickFolders(m)}
                    aria-expanded={picking?.mount === m}
                  >
                    {t('storage.dlna.choose')}
                  </Button>
                {/if}
                {#if picking?.mount === m}
                  {@const pk = picking}
                  <fieldset class="who">
                    <legend class="muted small">{t('storage.dlna.folders', { name: driveName(d) })}</legend>
                    {#if pk.error}
                      <Banner tone="danger" flat>{pk.error}</Banner>
                    {:else if !pk.folders}
                      <span class="muted small">{t('common.loading')}</span>
                    {:else if !pk.folders.length}
                      <span class="muted small">{t('storage.dlna.noFolders')}</span>
                    {:else}
                      {#each pk.folders as f (f)}
                        <label class="check">
                          <input
                            type="checkbox"
                            checked={pk.chosen.includes(f)}
                            onchange={(e) =>
                              (pk.chosen = e.currentTarget.checked
                                ? [...pk.chosen, f]
                                : pk.chosen.filter((x) => x !== f))}
                          />
                          {f.slice(m.length + 1)}
                        </label>
                      {/each}
                      <span class="muted tiny">{t('storage.dlna.allHint')}</span>
                      <Button size="sm" variant="primary" onclick={saveFolders} disabled={busy}>
                        {t('storage.dlna.saveFolders')}
                      </Button>
                    {/if}
                  </fieldset>
                {/if}
              {/each}
            </div>
          {/if}
          {#if failure?.card === 'dlna'}
            <Banner tone="danger" title={t('storage.saveFailed')} flat>{failure.text}</Banner>
          {/if}
        </Card>
      </FeatureGate>
    </div>
  </div>
{/if}

<style>
  .who {
    border: 0;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .check {
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 14px;
  }
  .users,
  .user-form {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .user-form :global(button) {
    align-self: flex-start;
  }
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: var(--radius-md);
    background: var(--accent-tint);
    color: var(--accent);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .head-text {
    flex: 1 1 320px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 19px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .mono,
  code {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
    margin-top: 16px;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
    display: flex;
    flex-direction: column;
    outline: none;
    scroll-margin: 80px;
  }
  .grid > * > :global(*) {
    flex: 1;
  }
  @media (min-width: 1180px) {
    .grid {
      align-items: stretch;
    }
    .wide {
      grid-column: span 7;
    }
    .narrow {
      grid-column: span 5;
      grid-row: span 2;
    }
  }
  .drives,
  .orphans {
    list-style: none;
    margin: 0;
    padding: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .drives li,
  .orphans li {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 12px;
    border-bottom: 1px solid var(--border);
  }
  .drives li:last-child,
  .orphans li:last-child {
    border-bottom: 0;
  }
  .drive-ico {
    width: 36px;
    height: 36px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken, var(--chart-grid));
    color: var(--ink-muted);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .drive,
  .orphan {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .orphan {
    gap: 2px;
  }
  .drive-head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px 8px;
  }
  .share {
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding-bottom: 12px;
    border-bottom: 1px solid var(--border);
  }
  .addr {
    display: grid;
    grid-template-columns: auto minmax(0, 1fr);
    gap: 4px 12px;
    align-items: center;
    margin: 4px 0 0;
    font-size: 13px;
  }
  .addr dt {
    color: var(--ink-muted);
  }
  .addr dd {
    margin: 0;
    display: flex;
    align-items: center;
    gap: 4px;
    min-width: 0;
  }
  .addr code {
    overflow-wrap: anywhere;
    user-select: all;
  }
  .dirs {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
</style>
