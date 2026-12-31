<!--
  @component
  Router packages (#403): dual WAN, smart queue, WireGuard and encrypted DNS are separate packages the router
  installs on its own once there is Internet (`orbo.packages wanted`). Shows what is still missing and why:
  installing, waiting for Internet, or failed with the reason, Try again and Don't install. Nothing when the
  router has them all, or does not need them. Used after the setup, on the Dashboard and on Packages.
-->
<script lang="ts">
  import { onMount } from 'svelte';
  import { backend, type ApiError, type Backend, type FeatureId, type WantedPackages } from '$api';
  import { t } from '$i18n';
  import { clockTime } from '$lib/apply/format';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import { describeError } from './describe';
  import { features as globalFeatures, type FeatureStore } from './features.svelte';

  interface Props {
    api?: Pick<Backend, 'packages'>;
    store?: FeatureStore;
    pollMs?: number;
  }

  let { api = backend, store = globalFeatures, pollMs = 5000 }: Props = $props();

  let w = $state.raw<WantedPackages | null>(null);
  let error = $state.raw<ApiError | null>(null);
  let busy = $state(false);

  const names = $derived((w?.features ?? []).map((id) => t(`feature.${id}.name`)).join(', '));
  const pct = $derived(Math.round((w?.job?.progress ?? 0) * 100));

  onMount(() => {
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const poll = async () => {
      const r = await api.packages.wanted();
      if (stopped) return;
      // An older router has no such call: nothing to show, nothing to ask again.
      if (r.ok) take(r.data);
      else if (!w) return;
      if (w && w.state !== 'none') timer = setTimeout(poll, pollMs);
    };
    void poll();
    return () => {
      stopped = true;
      clearTimeout(timer);
    };
  });

  function take(next: WantedPackages) {
    // Some arrived: their screens open up.
    if (w && next.features.length < w.features.length) void store.refresh();
    w = next;
  }

  async function want(ids: FeatureId[]) {
    busy = true;
    const r = await api.packages.want(ids);
    busy = false;
    error = r.ok ? null : r.error;
    if (r.ok) take(r.data);
  }
</script>

{#if w && w.state !== 'none'}
  <Banner
    tone={w.state === 'failed' ? 'warning' : 'info'}
    icon={w.state === 'failed' ? undefined : 'packages'}
    title={t(`wanted.${w.state}.title`)}
  >
    {#if w.state === 'failed'}
      {t(`wanted.failed.${w.error ?? 'install'}`, { names })}
      {#if w.retry_at}{t('wanted.failed.retry', { time: clockTime(w.retry_at) })}{/if}
    {:else}
      {t(`wanted.${w.state}.text`, { names, pct })}
    {/if}
    {#if w.message && w.state === 'failed'}
      <details>
        <summary>{t('error.details')}</summary>
        <span class="mono">{w.message}</span>
      </details>
    {/if}
    {#if error}{const d = $derived(describeError(error))}
      <p class="error">{d.reason} {d.fix}</p>{/if}
    {#snippet actions()}
      {#if w && (w.state === 'failed' || w.state === 'offline')}
        <Button size="sm" icon="refresh" disabled={busy} onclick={() => void want(w!.features)}>
          {t('common.retry')}
        </Button>
        <Button size="sm" variant="ghost" disabled={busy} onclick={() => void want([])}>
          {t('wanted.giveUp')}
        </Button>
      {/if}
    {/snippet}
  </Banner>
{/if}

<style>
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
    overflow-wrap: anywhere;
  }
  summary {
    display: flex;
    align-items: center;
    min-height: 24px;
    cursor: pointer;
    font-size: 13px;
  }
  .error {
    margin: 4px 0 0;
    color: var(--danger-ink, var(--danger));
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
