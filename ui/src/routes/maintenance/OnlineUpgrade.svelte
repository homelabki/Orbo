<!--
  @component
  Online upgrade (#252): the router asks the OpenWrt build server (Attended Sysupgrade) for an image
  of the new version that already holds the installed packages, checks it (SHA-256, free RAM,
  `sysupgrade -T`) and installs it keeping the settings. Orbo's own packages, which the server cannot
  build, come back by themselves after the restart. All through `orbo.firmware`; the image lands in
  `orbo.system`'s upload slot and `maintenance.sysupgrade` flashes it. Nothing leaves the browser:
  the router makes the requests, only when a button here is pressed.
-->
<script lang="ts">
  import { backend, type FirmwareStatus } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';

  interface Props {
    /** The upload slot changed (an image is ready or gone): Maintenance reloads its status. */
    onChange?: () => void;
  }
  let { onChange }: Props = $props();

  const fw = resource(() => backend.firmware.status());
  const st = $derived<FirmwareStatus | undefined>(fw.data);
  const RUNNING = ['checking', 'building', 'downloading', 'verifying'];
  const busy = $derived(!!st && RUNNING.includes(st.state));

  // Poll while the router works; tell Maintenance once the image is in (or out of) the upload slot.
  let lastState = '';
  $effect(() => {
    const s = st?.state ?? '';
    if (s !== lastState) {
      if ((s === 'ready' || lastState === 'ready') && lastState !== '') onChange?.();
      lastState = s;
    }
    if (!busy) return;
    const id = setTimeout(() => void fw.reload(), 2000);
    return () => clearTimeout(id);
  });

  let version = $state('');
  $effect(() => {
    const p = st?.plan;
    if (p && !p.versions.includes(version)) version = p.version;
  });

  let actionError = $state<string | null>(null);
  async function run(action: 'check' | 'build') {
    actionError = null;
    const r =
      action === 'check'
        ? await backend.firmware.check(version || undefined)
        : await backend.firmware.build(version);
    if (!r.ok) actionError = describeError(r.error).reason;
    await fw.reload();
  }
  async function cancel() {
    await backend.firmware.cancel();
    await fw.reload();
    onChange?.();
  }

  let confirm = $state(false);
  let flashing = $state(false);
  async function install() {
    flashing = true;
    const r = await backend.maintenance.sysupgrade({ keep: true });
    confirm = false;
    if (!r.ok) {
      flashing = false;
      actionError = describeError(r.error).reason;
      return;
    }
    toast({ tone: 'info', title: t('maint.fw.flashing'), body: t('maint.fw.flashingBody') });
  }

  const plan = $derived(st?.plan);
  const image = $derived(st?.image);
  const noRam = $derived(!!plan && plan.estimate > 0 && plan.estimate > st!.ram_max);
  const list = (names: string[]) => names.join(', ');
  const errorText = $derived.by(() => {
    const e = st?.error;
    if (!e) return null;
    const p = (e.params ?? {}) as Record<string, unknown>;
    const size = typeof p.size === 'number' ? formatSize(p.size) : '';
    const max = typeof p.max === 'number' ? formatSize(p.max) : '';
    return t(`maint.asu.err.${e.code}`, { size, max, version: String(p.version ?? plan?.version ?? '') });
  });
  const pct = $derived(
    st?.progress && st.progress.total ? Math.round((st.progress.received / st.progress.total) * 100) : 0,
  );
</script>

<Card title={t('maint.asu.title')}>
  <p class="small">{t('maint.asu.text')}</p>

  {#if !st}
    <span class="muted small">{t('maint.asu.loading')}</span>
  {:else}
    {#if plan}
      <div class="versions">
        <div class="text">
          <span class="muted tiny">{t('maint.asu.now')}</span>
          <strong class="mono small">{plan.current.version} · {plan.current.revision ?? '?'}</strong>
        </div>
        <Icon name="chevron-right" size={18} />
        <div class="text">
          <span class="muted tiny">{t('maint.asu.new')}</span>
          <strong class="mono small">{plan.version} · {plan.revision ?? '?'}</strong>
        </div>
        {#if plan.versions.length > 1}
          <Select
            label={t('maint.asu.version')}
            options={plan.versions}
            bind:value={version}
            disabled={busy || st.state === 'ready'}
          />
        {/if}
      </div>
      {#if plan.up_to_date}<p class="muted small">{t('maint.asu.upToDate')}</p>{/if}

      <div class="facts">
        <p class="small">
          {t('maint.asu.packages', { count: plan.packages.length, added: plan.added.length })}
        </p>
        {#if plan.reinstall.length}
          <p class="small">{t('maint.asu.reinstall', { list: list(plan.reinstall) })}</p>
        {/if}
        {#if plan.missing.length}
          <p class="small warn-text" role="note">
            {t('maint.asu.missing', { version: plan.version, list: list(plan.missing) })}
          </p>
        {/if}
        {#if plan.renamed.length}
          <p class="muted small">
            {t('maint.asu.renamed', {
              version: plan.version,
              list: plan.renamed.map((r) => (r.to ? `${r.from} → ${r.to}` : r.from)).join(', '),
            })}
          </p>
        {/if}
        <p class="muted small">
          {t('maint.asu.ram', { size: formatSize(plan.estimate), max: formatSize(st.ram_max) })}
        </p>
        {#if noRam}
          <p class="error" role="alert">
            {t('maint.asu.err.no-ram', { size: formatSize(plan.estimate), max: formatSize(st.ram_max) })}
          </p>
        {/if}
        <details>
          <summary>{t('maint.asu.showPackages', { count: plan.added.length })}</summary>
          <p class="mono tiny box">{list(plan.added) || '—'}</p>
        </details>
      </div>
    {/if}

    {#if st.state === 'checking'}
      <span class="muted small" aria-live="polite">{t('maint.asu.checking')}</span>
    {:else if st.state === 'building'}
      <div class="col" aria-live="polite">
        <strong class="small">
          {st.build?.status === 'queued'
            ? st.build.queue
              ? t('maint.asu.queued', { queue: st.build.queue })
              : t('maint.asu.queuedNone')
            : t('maint.asu.building')}
        </strong>
        <span class="muted small">{t('maint.asu.buildingHint')}</span>
      </div>
    {:else if st.state === 'downloading'}
      <Meter value={pct} label={t('maint.asu.downloading')} />
      {#if st.progress}
        <span class="muted small" aria-live="polite">
          {t('maint.fw.progress', {
            sent: formatSize(st.progress.received),
            total: formatSize(st.progress.total),
          })}
        </span>
      {/if}
    {:else if st.state === 'verifying'}
      <span class="muted small" aria-live="polite">{t('maint.asu.verifying')}</span>
    {:else if st.state === 'ready' && image}
      {#if image.check?.ok}
        <div class="check good">
          <Badge tone="success">{t('maint.asu.ready')}</Badge>
          <span class="small">{image.name} · {formatSize(image.size)}</span>
          <span class="mono tiny">SHA-256 {image.sha256}</span>
        </div>
      {:else}
        <div class="check bad" role="alert">
          <Badge tone="danger">{t('maint.asu.readyBad')}</Badge>
          <ul>
            {#each image.check?.messages ?? [] as m, i (i)}<li class="small">{m}</li>{/each}
          </ul>
        </div>
      {/if}
      {#if image.absent?.length}
        <p class="small warn-text">{t('maint.asu.absent', { list: list(image.absent) })}</p>
      {/if}
    {:else if st.state === 'failed' && st.error}
      <div class="check bad" role="alert">
        <Badge tone="danger">{t('maint.asu.failed')}</Badge>
        <span class="small">{errorText}</span>
        {#if st.error.code === 'build-failed' || st.error.code === 'server' || st.error.code === 'internal'}
          <pre class="mono tiny box">{st.error.message}</pre>
        {/if}
      </div>
    {:else if st.state === 'cancelled'}
      <span class="muted small">{t('maint.asu.cancelled')}</span>
    {/if}
    {#if actionError}<p class="error" role="alert">{actionError}</p>{/if}

    <div class="actions">
      {#if busy}
        <Button variant="ghost" onclick={cancel}>{t('maint.asu.stop')}</Button>
      {:else if st.state === 'ready' && image}
        <Button variant="primary" disabled={!image.check?.ok || flashing} onclick={() => (confirm = true)}>
          {t('maint.asu.install')}
        </Button>
        <Button variant="ghost" onclick={cancel}>{t('maint.asu.discard')}</Button>
      {:else if plan && (st.state === 'checked' || st.state === 'failed' || st.state === 'cancelled')}
        <Button
          variant="primary"
          disabled={noRam || (plan.reinstall.length > 0 && !plan.reinstall_auto)}
          onclick={() => run('build')}
        >
          {t('maint.asu.build')}
        </Button>
        <Button variant="ghost" icon="refresh" onclick={() => run('check')}>
          {t('maint.asu.checkAgain')}
        </Button>
      {:else}
        <Button variant="primary" icon="refresh" onclick={() => run('check')}>{t('maint.asu.check')}</Button>
      {/if}
    </div>

    <p class="muted tiny">{t('maint.asu.privacy', { server: plan?.server ?? 'sysupgrade.openwrt.org' })}</p>

    {#if plan}
      <details>
        <summary>{t('maint.advanced')}</summary>
        <pre class="mono box">{t('maint.asu.advanced', {
            server: plan.server,
            target: plan.target,
            profile: plan.profile,
            image: plan.image,
            hash: st.build?.hash ?? '—',
          })}</pre>
      </details>
    {/if}
  {/if}
</Card>

<Modal
  open={confirm}
  title={t('maint.asu.confirmTitle', { version: plan?.version ?? '' })}
  onClose={() => (confirm = false)}
  busy={flashing}
>
  <p class="small">
    {t('maint.asu.confirmText', { list: plan?.reinstall.length ? list(plan.reinstall) : 'Orbo' })}
  </p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (confirm = false)}>{t('maint.cancel')}</Button>
    <Button variant="primary" disabled={flashing} onclick={install}>{t('maint.fw.confirm')}</Button>
  {/snippet}
</Modal>

<style>
  .versions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px 16px;
  }
  .text {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .facts,
  .col {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .check {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 10px 12px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    overflow-wrap: anywhere;
  }
  .check ul {
    margin: 0;
    padding-left: 18px;
  }
  .check.bad {
    background: var(--danger-tint);
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 13px;
  }
  .warn-text {
    color: var(--ink);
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
    line-height: 17px;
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
  }
</style>
