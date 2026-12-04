<!--
  @component
  mesh (#250): satellites. Off: what it does, the mesh Wi-Fi package to install first (it replaces the stock
  wpad), the radio for the backhaul (radios whose driver cannot mesh say so) and Turn on. On: the backhaul
  (band, fixed channel, width), the pairing code a satellite needs (hidden until shown: it holds the Wi-Fi
  password) and Turn off. A satellite points to the Internet screen. Changes are staged into safe apply.
-->
<script lang="ts">
  import { backend, type MeshStatus } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import { radioBlocker, suggestedRadio } from '$lib/mesh/mesh';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import { href } from '$lib/router.svelte';
  import { toast } from '$lib/toast.svelte';
  import { bandLabel } from './format';

  interface Props {
    status: MeshStatus;
    /** Satellites seen now (#250, the network map), when known. */
    satellites?: number;
  }

  let { status: s, satellites }: Props = $props();

  $effect(() => {
    void features.ensure();
  });
  // svelte-ignore state_referenced_locally
  let radio = $state(suggestedRadio(s) ?? '');
  let show = $state(false);
  let copied = $state(false);
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const usable = $derived(s.radios.filter((r) => !radioBlocker(r)));
  const blocked = $derived(s.radios.filter((r) => radioBlocker(r) && r.band !== '6g'));
  // Installed since the status was read: the feature list says so first.
  const missing = $derived(!s.wpad.mesh && features.get('mesh')?.installed !== true);

  async function set(on: boolean) {
    failure = null;
    busy = true;
    const r = await apply.stageVia(
      () => backend.mesh.setHost(on, on ? radio : undefined),
      (d) => d.status,
    );
    busy = false;
    if (!r.ok) {
      const d = describeError(r.error);
      failure = `${d.reason} ${d.fix}`;
      return;
    }
    toast({ tone: 'info', title: t(on ? 'mesh.host.staged' : 'mesh.host.stagedOff') });
  }

  async function copy() {
    try {
      await navigator.clipboard.writeText(s.host?.code ?? '');
      copied = true;
      setTimeout(() => (copied = false), 2000);
    } catch {
      copied = false;
    }
  }
</script>

<Card title={t('mesh.host.title')} meta={s.role === 'main' ? t('mesh.host.on') : undefined}>
  <div class="body">
    {#if s.role === 'satellite'}
      <p>
        {t('mesh.host.isSatellite', { main: s.satellite?.main ?? t('mesh.theMain') })}
        <a href={href('/internet')}>{t('mesh.host.toInternet')}</a>
      </p>
    {:else if s.role === 'main' && s.host}
      {@const h = s.host}
      <p>
        {t('mesh.host.backhaul', { band: bandLabel(h.band), channel: h.channel, width: h.width })}
        {#if satellites !== undefined}
          {satellites === 1 ? t('mesh.host.satOne') : t('mesh.host.sats', { n: satellites })}
        {/if}
      </p>
      {#if h.code}
        <div class="code">
          <span class="label">{t('mesh.host.code')}</span>
          <code class:blur={!show}>{show ? h.code : '••••••••••••••••••••••••'}</code>
          <div class="row">
            <Button size="sm" variant="ghost" onclick={() => (show = !show)} aria-pressed={show}>
              {t(show ? 'wifi.hide' : 'wifi.show')}
            </Button>
            <Button size="sm" icon="check" onclick={() => void copy()}>
              {t(copied ? 'mesh.host.copied' : 'mesh.host.copy')}
            </Button>
          </div>
          <p class="muted small">{t('mesh.host.codeHint')}</p>
        </div>
      {:else}
        <Banner tone="warning" flat>{t('mesh.host.noCode')}</Banner>
      {/if}
      <div>
        <Button variant="danger-quiet" onclick={() => void set(false)} disabled={busy}>
          {t('mesh.host.off')}
        </Button>
      </div>
    {:else}
      <p class="muted">{t('mesh.host.lead')}</p>
      {#if missing}
        <InstallCard feature="mesh" />
      {:else if usable.length}
        <Select
          label={t('mesh.host.radio')}
          hint={t('mesh.host.radioHint')}
          options={usable.map((r) => ({ value: r.radio, label: bandLabel(r.band ?? r.radio) }))}
          bind:value={radio}
        />
        <div>
          <Button variant="primary" onclick={() => void set(true)} disabled={busy || !radio}>
            {t('mesh.host.turnOn')}
          </Button>
        </div>
      {:else}
        <Banner tone="warning" flat>{t('mesh.host.noRadio')}</Banner>
      {/if}
    {/if}
    {#if s.role !== 'satellite'}
      {#each blocked as r (r.radio)}
        <p class="muted small">
          {t(`mesh.radio.${radioBlocker(r)}`, { band: bandLabel(r.band ?? r.radio) })}
        </p>
      {/each}
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>
</Card>

<style>
  .body {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  .code {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .label {
    font-weight: 600;
    font-size: 13px;
  }
  code {
    font-family: var(--font-mono);
    font-size: 12px;
    overflow-wrap: anywhere;
    padding: 8px 10px;
    border: 1px solid var(--border);
    border-radius: var(--radius-sm, 8px);
    background: var(--surface-2, transparent);
  }
  .row {
    display: flex;
    gap: 8px;
  }
</style>
