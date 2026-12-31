<!--
  @component
  Shown in place of a feature whose package is missing: what the package does, its size, and Install.
  Install asks for confirmation, runs `apk add` through `orbo.packages install`, shows progress and the
  installer output, and refreshes the feature list when done (the FeatureGate around it then shows the
  feature). A failed install shows the reason, the last log lines and Try again.
-->
<script lang="ts">
  import type { FeatureId } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import { toast } from '$lib/toast.svelte';
  import { errorDetails, formatSize } from './describe';
  import { features as globalFeatures, type FeatureStore } from './features.svelte';
  import InstallConfirm from './InstallConfirm.svelte'; // install space (#210)
  import { describeInstallError } from './install-space'; // #221

  interface Props {
    feature: FeatureId;
    store?: FeatureStore;
    /** "Learn more" link; default: the package's page on openwrt.org. `null` hides it. */
    learnMore?: string | null;
    class?: string;
  }

  let { feature, store = globalFeatures, learnMore, class: cls }: Props = $props();

  const uid = $props.id();
  // Button types its rest props as a <button>; with `href` it renders an <a>, which takes these.
  const NEW_TAB = { target: '_blank', rel: 'noopener noreferrer' } as Record<string, string>;
  let confirming = $state(false);

  const info = $derived(store.get(feature));
  // #310: the stock package is installed; install adds Orbo's own build (`own`).
  const pk = $derived(info?.own ?? info);
  const pkgs = $derived(pk?.packages.length ? pk.packages : [feature]);
  const pkg = $derived(pkgs[0]!);
  const name = $derived(t(`feature.${feature}.name`));
  // tailscale (#209): a feature may say more than "a small package" (`feature.<id>.note`).
  // #403: Orbo's own builds are arm64 only; elsewhere OpenWrt's package is installed (`.note.stock`).
  const note = $derived.by(() => {
    const keys = [...(info?.variant === 'stock' && !info.own ? ['note.stock'] : []), 'note'];
    for (const k of keys) {
      const key = `feature.${feature}.${k}`;
      if (t(key) !== key) return t(key);
    }
    return t('install.note');
  });
  const bytes = $derived(pk?.installed_size ?? info?.size);
  const size = $derived(bytes ? formatSize(bytes) : null);
  const job = $derived(store.installs[feature]);
  const pct = $derived(job?.phase === 'running' ? Math.round((job.job.progress ?? 0) * 100) : 0);
  const log = $derived(job && 'job' in job && job.job ? job.job.log : []);
  const link = $derived(
    learnMore === null
      ? null
      : (learnMore ?? `https://openwrt.org/packages/pkgdata/${encodeURIComponent(pkg)}`),
  );

  async function install() {
    confirming = false;
    const r = await store.install(feature);
    if (r.phase === 'done')
      toast({
        tone: 'success',
        title: t('install.done', { package: pkg }),
        body: t('install.doneBody', { feature: name }),
      });
  }

  function details(): string {
    const lines: string[] = [];
    if (job?.phase === 'failed') {
      if (job.error) lines.push(errorDetails(job.error));
      else if (job.job?.error) lines.push(job.job.error);
    }
    return [...lines, ...log].join('\n');
  }
</script>

<section class={['install', cls]} aria-labelledby="{uid}-title">
  <span class="ico"><Icon name="packages" size={24} /></span>
  <h3 id="{uid}-title" class="title">{t('install.title', { feature: name, package: pkg })}</h3>
  <p class="about">{t(`feature.${feature}.about`)} {note}</p>

  {#if job?.phase === 'running'}
    <div class="progress" role="status">
      <span class="label">
        <span>{t('install.progress', { package: pkg })}</span>
        <span class="pct">{pct}%</span>
      </span>
      <Meter value={pct} label={t('install.progress', { package: pkg })} tone="accent" />
    </div>
    {#if log.length}
      <pre class="log" aria-label={t('install.log')}>{log.slice(-4).join('\n')}</pre>
    {/if}
  {:else if job?.phase === 'failed'}
    {const reason = $derived(job.error ? describeInstallError(job.error) : null)}
    <Banner tone="danger" title={t('install.failed', { package: pkg })}>
      {reason ? `${reason.reason} ${reason.fix}` : t('install.failedFix')}
      {#snippet actions()}
        <Button icon="refresh" onclick={() => (confirming = true)}>{t('common.retry')}</Button>
      {/snippet}
    </Banner>
    <details>
      <summary>{t('error.details')}</summary>
      <pre class="log">{details()}</pre>
    </details>
  {:else}
    <div class="actions">
      <Button variant="primary" icon="arrow-down" onclick={() => (confirming = true)}>
        {size ? t('install.button', { package: pkg, size }) : t('install.buttonNoSize', { package: pkg })}
      </Button>
      {#if link}
        <Button variant="ghost" iconEnd="external" href={link} {...NEW_TAB}>
          {t('install.learnMore')}
        </Button>
      {/if}
    </div>
  {/if}
</section>

<!-- install space (#210): checks the flash before the install, warns at 90 %, blocks when full. -->
<InstallConfirm
  open={confirming}
  check={() => store.checkSpace(feature)}
  title={t('install.confirmTitle', { package: pkg })}
  description={size
    ? t('install.confirmBody', { packages: pkgs.join(', '), size })
    : t('install.confirmBodyNoSize', { packages: pkgs.join(', ') })}
  onConfirm={install}
  onCancel={() => (confirming = false)}
>
  <p class="note">{t('install.confirmNeedsInternet')}</p>
</InstallConfirm>

<style>
  .install {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 12px;
    padding: 20px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    min-width: 0;
  }
  .ico {
    width: 48px;
    height: 48px;
    border-radius: 14px;
    background: var(--accent-tint);
    color: var(--accent-ink);
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .title {
    margin: 0;
    font-size: 16px;
    line-height: 24px;
    font-weight: 600;
  }
  .about,
  .note {
    margin: 0;
    color: var(--ink-muted);
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: var(--space-2);
  }
  .progress {
    display: flex;
    flex-direction: column;
    gap: 8px;
    width: 100%;
  }
  .label {
    display: flex;
    justify-content: space-between;
    gap: 8px;
    font-weight: 600;
  }
  .pct {
    font-variant-numeric: tabular-nums;
    color: var(--ink-muted);
  }
  .install > :global(.banner),
  details {
    width: 100%;
  }
  summary {
    display: flex;
    align-items: center;
    min-height: 24px;
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
  }
  .log {
    width: 100%;
    box-sizing: border-box;
    margin: 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    color: var(--ink-muted);
  }
  details .log {
    margin-top: 8px;
  }
  @media (max-width: 639px) {
    .actions,
    .actions > :global(*) {
      width: 100%;
    }
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
