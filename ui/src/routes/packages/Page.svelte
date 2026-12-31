<!--
  @component
  Packages (#67): what is installed, updates and the feeds (`orbo.packages`, #68). Orbo's optional
  features with Install or a link to their screen, and every package: installed, with updates, or
  searched in the feeds, with Update, Remove (confirmed) and Install. Changes run as one apk job at a
  time; the job panel follows it. The router refuses installs that would fill the flash.
-->
<script lang="ts">
  import {
    backend,
    type Feature,
    type FeatureId,
    type PackageFilter,
    type PackageInfo,
    type PackageJob,
  } from '$api';
  import { t } from '$i18n';
  import WantedPackages from '$lib/states/WantedPackages.svelte'; // router packages (#403)
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import type { IconName } from '$lib/icons';
  import { href } from '$lib/router.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import InstallConfirm from '$lib/states/InstallConfirm.svelte'; // install space (#210)
  import { checkInstallSpace, describeInstallError } from '$lib/states/install-space'; // install space (#210)
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import Segmented from '$lib/components/Segmented.svelte';

  const FEATURE_UI: Record<FeatureId, { icon: IconName; route: string }> = {
    mwan3: { icon: 'internet', route: '/internet' },
    sqm: { icon: 'qos', route: '/qos' },
    wireguard: { icon: 'vpn', route: '/vpn' },
    doh: { icon: 'dns', route: '/dns' }, // router packages (#403)
    igmpproxy: { icon: 'tv', route: '/lan' }, // TV box port (#425)
    map: { icon: 'internet', route: '/internet' }, // Free (#425)
    dslite: { icon: 'internet', route: '/internet' },
    nlbwmon: { icon: 'traffic', route: '/traffic' },
    ddns: { icon: 'dns', route: '/internet' },
    openvpn: { icon: 'vpn', route: '/vpn' },
    upnp: { icon: 'firewall', route: '/firewall' },
    reflector: { icon: 'smart-home', route: '/firewall' }, // casting and printers (#362)
    netifyd: { icon: 'apps', route: '/apps' }, // apps (#78)
    banip: { icon: 'firewall', route: '/firewall' }, // banip (#364)
    // storage (#77)
    storage: { icon: 'storage', route: '/storage' },
    smb: { icon: 'storage', route: '/storage' },
    dlna: { icon: 'storage', route: '/storage' },
    extroot: { icon: 'storage', route: '/storage' }, // install space (#251)
    ubi: { icon: 'storage', route: '/storage' },
    terminal: { icon: 'terminal', route: '/terminal' }, // terminal (#202)
    email: { icon: 'bell', route: '/notifications' }, // notifications (#253)
    relayd: { icon: 'wifi', route: '/internet' }, // bridge mode (#232)
    mesh: { icon: 'mesh', route: '/wifi' }, // mesh (#250)
    vxlan: { icon: 'mesh', route: '/wifi' }, // mesh networks (#367)
    tailscale: { icon: 'mesh', route: '/tailscale' }, // tailscale (#209)
    // home assistant (#258)
    mqtt: { icon: 'home', route: '/integrations' },
    mqtt_tls: { icon: 'home', route: '/integrations' },
    // backups (#255)
    'backup-crypt': { icon: 'backup', route: '/maintenance' },
    'backup-smb': { icon: 'backup', route: '/maintenance' },
    'backup-sftp': { icon: 'backup', route: '/maintenance' },
  };

  const status = resource(() => backend.packages.status());
  $effect(() => {
    void features.ensure();
  });

  let tab = $state<PackageFilter>('installed');
  let query = $state('');
  let list = $state.raw<PackageInfo[]>([]);
  let total = $state(0);
  let listError = $state<string | null>(null);
  let listLoading = $state(true);
  let seq = 0;

  async function loadList() {
    const n = ++seq;
    const q = query.trim();
    if (tab === 'available' && q.length < 2) {
      list = [];
      total = 0;
      listError = null;
      listLoading = false;
      return;
    }
    listLoading = true;
    const r = await backend.packages.list({ filter: tab, query: q || undefined, limit: 200 });
    if (n !== seq) return;
    listLoading = false;
    if (r.ok) {
      list = r.data.packages;
      total = r.data.total;
      listError = null;
    } else listError = describeError(r.error).reason;
  }

  // Reload the list when the tab or the search changes (search waits for typing to pause).
  let timer: ReturnType<typeof setTimeout> | undefined;
  $effect(() => {
    void tab;
    void query;
    clearTimeout(timer);
    timer = setTimeout(loadList, 250);
    return () => clearTimeout(timer);
  });

  /* ── jobs ──────────────────────────────────────────────────────────── */

  let job = $state<PackageJob | null>(null);
  // install space (#210): the package being added from the list, while its space is checked.
  let adding = $state<string | null>(null);
  const running = $derived(
    job?.state === 'running' || status.data?.job?.state === 'running' || adding !== null,
  );

  async function follow(j: PackageJob) {
    job = j;
    while (job && job.state === 'running') {
      await new Promise((r) => setTimeout(r, 1500));
      const r = await backend.packages.job(job.id);
      if (!r.ok) break;
      job = r.data;
    }
    if (job?.state === 'done')
      toast({
        tone: 'success',
        title: t(`pkg.job.done.${job.action ?? 'add'}`, { names: (job.packages ?? []).join(', ') }),
      });
    else if (job?.state === 'failed')
      toast({ tone: 'danger', title: t('pkg.job.failed'), body: job.error ?? '' });
    await Promise.all([status.reload(), features.refresh(), loadList()]);
  }

  async function start(p: Promise<import('$api').Result<PackageJob>>) {
    const r = await p;
    if (!r.ok) {
      const code = Object.values(r.error.fields ?? {})[0];
      toast({
        tone: 'danger',
        title: t('pkg.job.refused'),
        // #221: apk's own refusal (its last lines) when it cannot find a package.
        body: code === 'not-found' ? r.error.message : describeInstallError(r.error).reason,
      });
      return;
    }
    void follow(r.data);
  }

  // Feature installs ask first and say what they download and how much flash they take (#48).
  let installing = $state.raw<Feature | null>(null);
  const installSize = $derived(installing?.installed_size ?? installing?.size);
  async function confirmInstall() {
    const f = installing;
    installing = null;
    if (!f) return;
    const r = await features.install(f.id);
    if (r.phase === 'done')
      toast({
        tone: 'success',
        title: t('install.done', { package: f.packages[0] ?? f.id }),
        body: t('install.doneBody', { feature: t(`feature.${f.id}.name`) }),
      });
    else if (r.phase === 'failed')
      toast({
        tone: 'danger',
        title: t('install.failed', { package: f.packages[0] ?? f.id }),
        body: r.error ? describeInstallError(r.error).reason : (r.job?.error ?? t('install.failedFix')),
      });
  }

  function confirmAdd() {
    const name = adding;
    adding = null;
    if (name) void start(backend.packages.add([name]));
  }

  let removing = $state<PackageInfo | null>(null);
  const confirmRemove = () => {
    const p = removing;
    removing = null;
    if (p) void start(backend.packages.remove([p.name]));
  };

  const st = $derived(status.data);
  const flashPct = $derived(st?.flash ? Math.round((st.flash.used / st.flash.total) * 100) : 0);
  const listsAt = $derived(
    st?.lists_at
      ? new Date(st.lists_at * 1000).toLocaleString([], {
          weekday: 'short',
          hour: '2-digit',
          minute: '2-digit',
          hourCycle: 'h23',
        })
      : null,
  );
  const featureRows = $derived(features.list ?? []);
  const MB = (b: number) => formatSize(b);
</script>

{#if status.status === 'loading' && !st}
  <LoadingSkeleton shape="grid" count={3} what={t('pkg.what')} />
{:else if !st}
  {#if status.error}
    <ErrorBanner
      error={status.error}
      what={t('pkg.what')}
      reassure
      at={status.failedAt}
      retrying={status.refreshing}
      onRetry={status.reload}
    />
  {/if}
{:else}
  <div class="head">
    <h2 class="title">
      {st.upgradable
        ? t('pkg.head.updates', { count: st.installed, updates: st.upgradable })
        : t('pkg.head.none', { count: st.installed })}
    </h2>
    <Button icon="refresh" disabled={running} onclick={() => start(backend.packages.update())}>
      {t('pkg.check')}
    </Button>
    {#if st.upgradable}
      <Button
        variant="primary"
        icon="arrow-down"
        disabled={running}
        onclick={() => start(backend.packages.upgrade())}
      >
        {t('pkg.updateAll', { count: st.upgradable })}
      </Button>
    {/if}
  </div>

  {#if job}
    <Card
      title={t(`pkg.job.title.${job.action ?? 'add'}`, {
        names: (job.packages ?? []).join(', ') || t('pkg.job.all'),
      })}
    >
      {#if job.state === 'running'}
        <Meter value={Math.round((job.progress ?? 0) * 100)} label={t('pkg.job.progress')} />
      {:else}
        <Badge tone={job.state === 'done' ? 'success' : 'danger'}>{t(`pkg.job.state.${job.state}`)}</Badge>
      {/if}
      <pre class="mono box" aria-live="polite">{job.log.join('\n')}</pre>
      {#if job.state !== 'running'}
        <div>
          <Button variant="ghost" size="sm" onclick={() => (job = null)}>{t('pkg.job.close')}</Button>
        </div>
      {/if}
    </Card>
  {/if}

  <section class="summary" aria-label={t('pkg.summary')}>
    <Stat
      label={t('pkg.stat.installed')}
      value={t('pkg.stat.count', { count: st.installed })}
      sub={st.user !== undefined ? t('pkg.stat.user', { count: st.user }) : undefined}
    />
    <Stat label={t('pkg.stat.updates')} value={String(st.upgradable)} />
    {#if st.flash}
      <div class="flash">
        <span class="label">{t('pkg.stat.free')}</span>
        <span class="value">{MB(st.flash.free)}</span>
        <Meter
          value={flashPct}
          label={t('pkg.stat.flashLabel', { used: MB(st.flash.used), total: MB(st.flash.total) })}
        />
        <span class="sub">
          {t('pkg.stat.flashSub', { used: MB(st.flash.used), total: MB(st.flash.total) })}
        </span>
      </div>
    {/if}
    <div class="feeds small">
      <strong>{t('pkg.feeds.apk')}</strong>
      <span class="muted">
        {t('pkg.feeds.list', { list: st.feeds.map((f) => (f.orbo ? 'Orbo' : f.name)).join(', ') })}
      </span>
      {#if !st.orbo_feed}<span class="muted">{t('pkg.feeds.noOrbo')}</span>{/if}
      {#if listsAt}<span class="muted">{t('pkg.feeds.updated', { when: listsAt })}</span>{/if}
    </div>
  </section>

  <WantedPackages />

  <Card title={t('pkg.features.title')} meta={t('pkg.features.meta')}>
    <ul class="features">
      {#each featureRows as f (f.id)}
        {const ui = $derived(FEATURE_UI[f.id])}
        {const inst = $derived(features.installs[f.id])}
        <li>
          <span class={['f-ico', f.installed && 'on']}><Icon name={ui.icon} size={18} /></span>
          <div class="f-text">
            <span class="f-name">
              <strong>{t(`feature.${f.id}.name`)}</strong>
              <Badge tone={f.installed ? 'success' : 'neutral'}>
                {t(f.installed ? 'pkg.installed' : 'pkg.notInstalled')}
              </Badge>
            </span>
            <span class="muted tiny">
              <span class="mono">{f.packages.join(' + ')}</span> · {t(`pkg.feature.${f.id}`)}
            </span>
          </div>
          {#if f.installed}
            <a class="link" href={href(ui.route)}>
              {t('pkg.open', { name: t(`feature.${f.id}.name`) })}
              <Icon name="chevron-right" size={14} />
            </a>
          {:else if inst?.phase === 'running'}
            <span class="muted small">
              {t('pkg.installing', { pct: Math.round((inst.job.progress ?? 0) * 100) })}
            </span>
          {:else}
            <Button size="sm" icon="plus" disabled={running} onclick={() => (installing = f)}>
              {f.installed_size ? t('pkg.installSize', { size: MB(f.installed_size) }) : t('pkg.install')}
            </Button>
          {/if}
        </li>
      {/each}
    </ul>
  </Card>

  <Card title={t('pkg.all.title')}>
    <div class="tools">
      <Segmented
        plain
        label={t('pkg.all.view')}
        options={[
          { value: 'installed', label: t('pkg.tab.installed') },
          { value: 'upgradable', label: t('pkg.tab.updates', { count: st.upgradable }) },
          { value: 'available', label: t('pkg.tab.available') },
        ]}
        bind:value={tab}
      />
      <TextField
        class="search"
        label={t('pkg.search')}
        icon="search"
        placeholder={t('pkg.searchHint')}
        bind:value={query}
      />
      <span class="muted small">
        {tab === 'available' && query.trim().length < 2
          ? t('pkg.searchFeeds')
          : t('pkg.showing', { shown: list.length, total })}
      </span>
    </div>
    {#if listError}<p class="error" role="alert">{listError}</p>{/if}
    {#if list.length}
      <!-- Scrolls sideways when the columns do not fit: focusable so the keyboard can scroll it. -->
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <div class="table-wrap" tabindex="0" role="region" aria-label={t('pkg.all.title')}>
        <table class="pk" aria-busy={listLoading}>
          <thead>
            <tr>
              <th scope="col">{t('pkg.col.name')}</th>
              <th scope="col">{t('pkg.col.version')}</th>
              <th scope="col" class="r">{t('pkg.col.size')}</th>
              <th scope="col">{t('pkg.col.desc')}</th>
              <th scope="col" class="r">{t('pkg.col.action')}</th>
            </tr>
          </thead>
          <tbody>
            {#each list as p (p.name)}
              <tr>
                <td class="mono name">{p.name}</td>
                <td class="mono">
                  {p.version}{#if p.new_version}<span class="accent next">→ {p.new_version}</span>{/if}
                </td>
                <td class="r num">{p.installed_size ? MB(p.installed_size) : ''}</td>
                <td class="desc">{p.description ?? ''}</td>
                <td class="r act">
                  {#if !p.installed}
                    <Button
                      size="sm"
                      icon="plus"
                      disabled={running}
                      aria-label={t('pkg.installName', { name: p.name })}
                      onclick={() => (adding = p.name)}
                    >
                      {t('pkg.install')}
                    </Button>
                  {:else}
                    {#if p.new_version}
                      <Button
                        size="sm"
                        disabled={running}
                        aria-label={t('pkg.updateName', { name: p.name })}
                        onclick={() => start(backend.packages.upgrade([p.name]))}
                      >
                        {t('pkg.update')}
                      </Button>
                    {/if}
                    {#if p.blocked}
                      <span class="muted tiny" title={t(`pkg.blocked.${p.blocked}.why`)}>
                        {t(`pkg.blocked.${p.blocked}`)}
                      </span>
                    {:else}
                      <Button
                        size="sm"
                        variant="danger-quiet"
                        disabled={running}
                        aria-label={t('pkg.removeName', { name: p.name })}
                        onclick={() => (removing = p)}
                      >
                        {t('pkg.remove')}
                      </Button>
                    {/if}
                  {/if}
                </td>
              </tr>
            {/each}
          </tbody>
        </table>
      </div>
    {:else if !listLoading && !(tab === 'available' && query.trim().length < 2)}
      <p class="muted small">{t('pkg.empty')}</p>
    {/if}
    <details>
      <summary>{t('pkg.advanced')}</summary>
      <pre class="mono box">{st.feeds.map((f) => f.url).join('\n')}</pre>
    </details>
  </Card>
{/if}

<!-- install space (#210): every install checks the flash first (warns at 90 %, blocks when full). -->
<InstallConfirm
  open={!!installing}
  check={() => features.checkSpace(installing!.id)}
  title={t('install.confirmTitle', { package: installing?.packages[0] ?? '' })}
  description={installSize
    ? t('install.confirmBody', { packages: installing?.packages.join(', ') ?? '', size: MB(installSize) })
    : t('install.confirmBodyNoSize', { packages: installing?.packages.join(', ') ?? '' })}
  onConfirm={confirmInstall}
  onCancel={() => (installing = null)}
>
  <p class="small">{t('install.confirmNeedsInternet')}</p>
</InstallConfirm>

<!-- A package from the list: no dialog unless the flash would be 90 % full or the package does not fit. -->
<InstallConfirm
  open={!!adding}
  ask={false}
  check={() => checkInstallSpace(backend, { packages: [adding!] })}
  title={t('install.confirmTitle', { package: adding ?? '' })}
  onConfirm={confirmAdd}
  onCancel={() => (adding = null)}
/>

<Modal
  open={!!removing}
  title={t('pkg.removeTitle', { name: removing?.name ?? '' })}
  onClose={() => (removing = null)}
>
  <p class="small">{t('pkg.removeText')}</p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (removing = null)}>{t('pkg.cancel')}</Button>
    <Button variant="danger" onclick={confirmRemove}>{t('pkg.remove')}</Button>
  {/snippet}
</Modal>

<style>
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .title {
    margin: 0;
    flex: 1 1 420px;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .summary {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 220px), 1fr));
    gap: 16px;
    align-items: center;
    padding: 16px 20px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
  .flash {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
  }
  .flash .label,
  .flash .sub {
    font-size: 12px;
    color: var(--ink-muted);
  }
  .flash .value {
    font-size: 24px;
    font-weight: 600;
  }
  .feeds {
    display: flex;
    flex-direction: column;
    gap: 4px;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .features {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(min(100%, 420px), 1fr));
    gap: 0 24px;
  }
  .features li {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 10px 0;
    border-bottom: 1px solid var(--border);
    min-width: 0;
  }
  .f-ico {
    width: 36px;
    height: 36px;
    flex-shrink: 0;
    border-radius: var(--radius-md);
    display: flex;
    align-items: center;
    justify-content: center;
    background: var(--surface-sunken);
    color: var(--ink-muted);
  }
  .f-ico.on {
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .f-text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 1px;
  }
  .f-name {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .link {
    font-size: 13px;
    min-height: 44px;
    display: inline-flex;
    align-items: center;
    gap: 2px;
    white-space: nowrap;
  }
  .tools {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px;
  }
  .tools :global(.search) {
    flex: 1 1 280px;
  }
  .tools :global(.search .label) {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .table-wrap {
    overflow-x: auto;
  }
  .pk {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  .pk th,
  .pk td {
    text-align: left;
    padding: 6px 8px;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  .pk th {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
    white-space: nowrap;
  }
  .pk .r {
    text-align: right;
  }
  .pk .name {
    font-weight: 600;
    white-space: nowrap;
  }
  .pk .desc {
    min-width: 200px;
  }
  .pk .act {
    white-space: nowrap;
  }
  .pk .act :global(.btn) {
    margin-left: 6px;
  }
  .accent {
    color: var(--accent-ink);
  }
  .next {
    margin-left: 6px;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 13px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  p {
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .tiny {
    font-size: 12px;
    line-height: 16px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .mono {
    font-family: var(--font-mono);
  }
  details summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
  .box {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    max-height: 240px;
    overflow: auto;
  }
</style>
