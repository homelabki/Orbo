<!--
  @component
  self-update (#225), in Settings › About: Orbo's installed version (from apk), "Check for updates"
  (`apk update` job, then `orbo.packages self`), the newer version with a link to its release notes,
  and "Update Orbo" (`apk upgrade orbo` through the packages job flow, refused by the router when the
  flash cannot take it). The upgrade replaces this UI: the job is followed through failed calls while
  rpcd and uhttpd reload, then `self` is polled until the router answers with the new version, and
  the page reloads (in the demo the state just updates). Also shows the signing key's fingerprint.
-->
<script lang="ts">
  import { backend, isDemo, type OrboSelf, type PackageJob } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { describeError } from '$lib/states/describe';
  import { toast } from '$lib/toast.svelte';
  import { VERSION } from '$lib/version';
  import {
    checkForUpdate,
    followJob,
    hardReload,
    plainVersion,
    releaseUrl,
    shortFingerprint,
    TIMING,
    waitForVersion,
    type Timing,
  } from './selfupdate';

  interface Props {
    /** Tests pass a fast clock. */
    timing?: Timing;
    /** Tests replace the page reload. */
    reload?: () => void | Promise<void>;
  }

  let { timing = TIMING, reload = () => hardReload() }: Props = $props();

  type Phase = 'idle' | 'checking' | 'updating' | 'restarting' | 'reloading';

  let self = $state<OrboSelf | null>(null);
  let phase = $state<Phase>('idle');
  let progress = $state(0);
  let error = $state<string | null>(null);
  let log = $state<string[]>([]);
  let confirming = $state(false);
  let timedOut = $state(false);

  async function load() {
    const r = await backend.packages.self();
    if (r.ok) self = r.data;
  }
  void load();

  const installed = $derived(self?.installed ? plainVersion(self.installed) : VERSION);
  const busy = $derived(phase !== 'idle');
  // Updated behind this page's back (SSH, another browser): the router runs a newer Orbo.
  const stale = $derived(
    !isDemo && phase === 'idle' && !!self?.installed && plainVersion(self.installed) !== VERSION,
  );

  const onJob = (j: PackageJob) => {
    progress = j.progress ?? progress;
    log = j.log;
  };

  function refused(e: import('$api').ApiError): string {
    const code = Object.values(e.fields ?? {})[0];
    return e.kind === 'conflict'
      ? t('pkg.job.busy')
      : code === 'no-space'
        ? t('pkg.job.noSpace')
        : code === 'not-found'
          ? e.message
          : describeError(e).reason;
  }

  async function check() {
    phase = 'checking';
    error = null;
    progress = 0;
    const r = await checkForUpdate(backend, onJob, timing);
    phase = 'idle';
    if (r.ok) {
      self = r.data;
      toast({
        tone: 'info',
        title: r.data.available
          ? t('settings.update.found', { version: plainVersion(r.data.available) })
          : t('settings.update.upToDate'),
      });
    } else if ('job' in r) {
      error = r.job.error ?? t('pkg.job.failed');
      log = r.job.log;
      await load();
    } else error = refused(r.error);
  }

  async function update() {
    confirming = false;
    const from = self?.installed ?? '';
    const target = self?.available;
    if (!target) return;
    phase = 'updating';
    error = null;
    timedOut = false;
    progress = 0;
    log = [];
    const start = await backend.packages.upgrade(['orbo']);
    if (!start.ok) {
      phase = 'idle';
      error = refused(start.error);
      return;
    }
    onJob(start.data);
    const end = await followJob(backend, start.data, onJob, timing);
    if (end?.state === 'failed') {
      phase = 'idle';
      error = end.error ?? t('pkg.job.failed');
      log = end.log;
      await load();
      return;
    }
    // Done, or the job could not be read any more (rpcd went away for longer): ask the router.
    phase = 'restarting';
    if (!(await waitForVersion(backend, from, target, timing))) {
      phase = 'idle';
      timedOut = true;
      return;
    }
    if (isDemo) {
      phase = 'idle';
      await load();
      toast({ tone: 'success', title: t('settings.update.done', { version: plainVersion(target) }) });
      return;
    }
    phase = 'reloading';
    await reload();
  }
</script>

<div class="update" id="orbo-update" data-testid="orbo-update">
  <div class="row">
    <div class="text">
      <strong>{t('settings.update.installed', { version: installed })}</strong>
      {#if phase === 'checking'}
        <span class="muted small">{t('settings.update.checking')}</span>
      {:else if self?.available}
        <span class="small">
          <Badge tone="info">
            {t('settings.update.available', { version: plainVersion(self.available) })}
          </Badge>
          <a href={releaseUrl(self.available)} target="_blank" rel="noopener noreferrer">
            {t('settings.update.notes')}
            <Icon name="external" size={14} />
          </a>
        </span>
      {:else if self}
        <span class="muted small">
          {self.lists_at
            ? t('settings.update.upToDateAt', {
                when: new Date(self.lists_at * 1000).toLocaleString([], {
                  weekday: 'short',
                  hour: '2-digit',
                  minute: '2-digit',
                  hourCycle: 'h23',
                }),
              })
            : t('settings.update.upToDate')}
        </span>
      {/if}
    </div>
    {#if self?.available}
      <Button variant="primary" icon="arrow-down" disabled={busy} onclick={() => (confirming = true)}>
        {t('settings.update.update')}
      </Button>
    {:else}
      <Button icon="refresh" disabled={busy} onclick={() => void check()}>
        {t('settings.update.check')}
      </Button>
    {/if}
  </div>

  {#if phase === 'updating' || phase === 'restarting' || phase === 'reloading'}
    <div class="progress" aria-live="polite">
      <span class="small">
        {phase === 'updating'
          ? t('settings.update.updating', { pct: Math.round(progress * 100) })
          : phase === 'restarting'
            ? t('settings.update.restarting')
            : t('settings.update.reloading')}
      </span>
      <Meter value={phase === 'updating' ? Math.round(progress * 100) : 100} label={t('pkg.job.progress')} />
    </div>
  {/if}

  {#if error}
    <Banner tone="danger" title={t('settings.update.failed')}>
      <p class="small">{error}</p>
      {#if log.length}<pre class="mono small box">{log.join('\n')}</pre>{/if}
    </Banner>
  {/if}

  {#if timedOut}
    <Banner tone="warning" title={t('settings.update.timeout')}>
      {#snippet actions()}
        <Button size="sm" onclick={() => void reload()}>{t('settings.update.reload')}</Button>
      {/snippet}
      <p class="small">{t('settings.update.timeoutText')}</p>
    </Banner>
  {:else if stale && self}
    <Banner tone="info" title={t('settings.update.stale', { version: plainVersion(self.installed) })}>
      {#snippet actions()}
        <Button size="sm" onclick={() => void reload()}>{t('settings.update.reload')}</Button>
      {/snippet}
    </Banner>
  {/if}

  {#if self && !self.feed}
    <p class="muted small">{t('settings.update.noFeed')}</p>
  {/if}
  {#if self}
    <p class="muted small key">
      {#if self.fingerprint}
        {t('settings.update.key')}
        <code class="mono" title={self.fingerprint}>{shortFingerprint(self.fingerprint)}</code>
      {:else}
        {t('settings.update.noKey')}
      {/if}
    </p>
  {/if}
</div>

<Modal
  open={confirming}
  icon="arrow-down"
  title={t('settings.update.confirmTitle', { version: plainVersion(self?.available ?? '') })}
  onClose={() => (confirming = false)}
>
  <p class="small">{t('settings.update.confirmText')}</p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (confirming = false)}>{t('pkg.cancel')}</Button>
    <Button variant="primary" icon="arrow-down" onclick={() => void update()}>
      {t('settings.update.update')}
    </Button>
  {/snippet}
</Modal>

<style>
  .update {
    display: grid;
    gap: 10px;
    margin-bottom: 14px;
  }
  .row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    flex-wrap: wrap;
  }
  .text {
    display: grid;
    gap: 4px;
  }
  .text a {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    margin-left: 6px;
  }
  .progress {
    display: grid;
    gap: 6px;
  }
  .box {
    max-height: 120px;
    overflow: auto;
    white-space: pre-wrap;
    margin: 6px 0 0;
  }
  .key code {
    word-break: break-all;
  }
</style>
