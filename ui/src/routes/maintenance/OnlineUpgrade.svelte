<!--
  @component
  Online upgrade (#252): the router asks the OpenWrt build server (Attended Sysupgrade) for an image
  of the new version that already holds the installed packages, checks it (SHA-256, free RAM,
  `sysupgrade -T`) and installs it keeping the settings; Orbo's own packages come back by themselves
  after the restart. Through `orbo.firmware`; the image lands in `orbo.system`'s upload slot and
  `maintenance.sysupgrade` flashes it. The router makes the requests, only on a button press here.
-->
<script lang="ts">
  import { backend, type FirmwareStatus } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Select from '$lib/components/Select.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';

  /**
   * `onChange`: the upload slot changed (an image is ready or gone), Maintenance reloads.
   * `onInstall`: Maintenance's own install confirmation (the image is its upload).
   */
  let { onChange, onInstall }: { onChange?: () => void; onInstall?: () => void } = $props();

  const fw = resource(() => backend.firmware.status());
  const st = $derived<FirmwareStatus | undefined>(fw.data);
  const busy = $derived(!!st && ['checking', 'building', 'downloading', 'verifying'].includes(st.state));
  const plan = $derived(st?.plan);
  const image = $derived(st?.image);

  // Poll while the router works; tell Maintenance when the image comes or goes.
  let last = '';
  $effect(() => {
    const s = st?.state ?? '';
    if (s !== last) {
      if (last && (s === 'ready' || last === 'ready')) onChange?.();
      last = s;
    }
    if (!busy) return;
    const id = setTimeout(() => void fw.reload(), 2000);
    return () => clearTimeout(id);
  });

  let version = $state('');
  $effect(() => {
    if (plan && !plan.versions.includes(version)) version = plan.version;
  });

  let error = $state<string | null>(null);
  async function act(fn: () => ReturnType<typeof backend.firmware.status>) {
    error = null;
    const r = await fn();
    if (!r.ok) error = describeError(r.error).reason;
    await fw.reload();
    onChange?.();
  }

  const size = (n: unknown) => (typeof n === 'number' ? formatSize(n) : '?');
  const noRam = $derived(!!st && !!plan && plan.estimate > st.ram_max);
  const errorText = $derived.by(() => {
    const e = st?.error;
    if (!e) return null;
    if (e.code === 'no-ram')
      return t('maint.asu.err.ram', { size: size(e.params?.size), max: size(e.params?.max) });
    return `${t('maint.asu.err.failed')}\n${e.message}`;
  });
</script>

<Card title={t('maint.asu.title')}>
  <p class="small">{t('maint.asu.text')}</p>
  {#if st}
    {#if plan}
      <div class="row">
        <strong class="mono small">
          {plan.current.version} ({plan.current.revision}) → {plan.version} ({plan.revision})
        </strong>
        {#if plan.versions.length > 1}
          <Select label={t('pkg.col.version')} options={plan.versions} bind:value={version} disabled={busy} />
        {/if}
      </div>
      <details class="small">
        <summary>
          {t('maint.asu.packages', { count: plan.packages.length, added: plan.added.length })}
        </summary>
        <p class="mono tiny">{plan.added.join(' ')}</p>
      </details>
      {#if plan.reinstall.length}
        <p class="small">{t('maint.asu.reinstall', { list: plan.reinstall.join(', ') })}</p>
      {/if}
      {#if plan.missing.length}
        <p class="small">{t('maint.asu.missing', { list: plan.missing.join(', ') })}</p>
      {/if}
      <p class={['small', noRam ? 'error' : 'muted']}>
        {t(noRam ? 'maint.asu.err.ram' : 'maint.asu.ram', {
          size: size(plan.estimate),
          max: size(st.ram_max),
        })}
      </p>
    {/if}

    {#if st.state === 'downloading' && st.progress}
      <Meter
        value={Math.round((100 * st.progress.received) / (st.progress.total || 1))}
        label={t('maint.asu.downloading')}
      />
    {:else if busy}
      <span class="muted small" aria-live="polite">
        {st.state === 'building'
          ? st.build?.status === 'queued' && st.build.queue
            ? t('maint.asu.queued', { queue: st.build.queue })
            : t('maint.asu.building')
          : t(st.state === 'verifying' ? 'maint.fw.checking' : 'maint.asu.checking')}
      </span>
    {:else if st.state === 'ready' && image}
      <div class={['check', !image.check?.ok && 'bad']}>
        <Badge tone={image.check?.ok ? 'success' : 'danger'}>
          {t(image.check?.ok ? 'maint.fw.ok' : 'maint.fw.bad')}
        </Badge>
        {#each image.check?.messages ?? [] as m, i (i)}<span class="small">{m}</span>{/each}
        <span class="mono tiny">{image.name} · SHA-256 {image.sha256}</span>
      </div>
    {:else if st.state === 'failed' && errorText}
      <p class="check bad small" role="alert">{errorText}</p>
    {/if}
    {#if error}<p class="error small" role="alert">{error}</p>{/if}

    <div class="row">
      {#if busy}
        <Button variant="ghost" onclick={() => act(backend.firmware.cancel)}>{t('maint.cancel')}</Button>
      {:else if st.state === 'ready' && image}
        <Button variant="primary" disabled={!image.check?.ok} onclick={onInstall}>
          {t('maint.fw.confirm')}
        </Button>
        <Button variant="ghost" onclick={() => act(backend.firmware.cancel)}>{t('maint.fw.discard')}</Button>
      {:else}
        {#if plan && st.state !== 'idle'}
          <Button
            variant="primary"
            disabled={noRam || (plan.reinstall.length > 0 && !plan.reinstall_auto)}
            onclick={() => act(() => backend.firmware.build(version))}
          >
            {t('maint.asu.build')}
          </Button>
        {/if}
        <Button
          variant={plan ? 'ghost' : 'primary'}
          icon="refresh"
          onclick={() => act(() => backend.firmware.check(version || undefined))}
        >
          {t('maint.asu.check')}
        </Button>
      {/if}
    </div>
    <p class="muted tiny">
      {t('maint.asu.privacy', { server: plan?.server ?? 'https://sysupgrade.openwrt.org' })}
    </p>
  {/if}
</Card>

<style>
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px 16px;
  }
  .check {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 10px 12px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    overflow-wrap: anywhere;
    white-space: pre-line;
  }
  .bad {
    background: var(--danger-tint);
  }
  .error {
    color: var(--danger);
  }
  .muted {
    color: var(--ink-muted);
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
    overflow-wrap: anywhere;
  }
  summary {
    cursor: pointer;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
</style>
