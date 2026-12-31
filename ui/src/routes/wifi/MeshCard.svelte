<!--
  @component
  mesh (#250): satellites. Off: what it does, the mesh Wi-Fi package to install first (it replaces the stock
  wpad), the radio for the backhaul (radios whose driver cannot mesh say so) and Turn on. On: the backhaul
  (band, fixed channel, width), the pairing code a satellite needs (folded: it holds the Wi-Fi password)
  and Turn off. A satellite points to the Internet screen. Changes are staged into safe apply.
-->
<script lang="ts">
  import { backend, type MeshStatus } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { radioBlocker, suggestedRadio } from '$lib/mesh/mesh';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import { href } from '$lib/router.svelte';
  import { bandLabel } from './format';

  let { status: s }: { status: MeshStatus } = $props();

  $effect(() => {
    void features.ensure();
  });
  // svelte-ignore state_referenced_locally
  let radio = $state(suggestedRadio(s) ?? '');
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const usable = $derived(s.radios.filter((r) => !radioBlocker(r)));
  const blocked = $derived(s.radios.filter((r) => radioBlocker(r)?.startsWith('driver')));
  // Installed since the status was read: the feature list says so first.
  const missing = $derived(!s.wpad.mesh && features.get('mesh')?.installed !== true);

  // Guest and Smart home over the mesh link (#367, experimental)
  const noVxlan = $derived(!s.vxlan && features.get('vxlan')?.installed !== true);
  const carried = $derived(s.side ?? []);
  const down = $derived(carried.filter((n) => !n.up).map((n) => t(`mesh.side.${n.network}`)));

  async function set(on: boolean, side?: boolean) {
    failure = null;
    busy = true;
    const r = await apply.stageVia(
      () => backend.mesh.setHost(on, on ? (s.host?.radio ?? radio) : undefined, side),
      (d) => d.status,
    );
    busy = false;
    if (!r.ok) {
      const d = describeError(r.error);
      failure = `${d.reason} ${d.fix}`;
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
      {#if down.length}<Banner tone="warning" flat>
          {t('mesh.side.down', { networks: down.join(', ') })}
        </Banner>{/if}
    {:else if s.role === 'ap' || s.role === 'switch'}
      <!-- access point mode (#345): no backhaul to host -->
      <p>
        {t('ap.wifi', { gateway: s.upstream?.gateway ?? t('ap.yourRouter') })}
        <a href={href('/internet')}>{t('mesh.host.toInternet')}</a>
      </p>
    {:else if s.role === 'main' && s.host}
      {const h = $derived(s.host)}
      <p>{t('mesh.host.backhaul', { band: bandLabel(h.band), channel: h.channel, width: h.width })}</p>
      {#if h.code}
        <details>
          <summary>{t('mesh.host.code')}</summary>
          <code>{h.code}</code>
          <p class="muted small">{t('mesh.host.codeHint')}</p>
        </details>
      {/if}
      {#if s.side_nets?.length}
        {#if noVxlan && !carried.length}
          <details>
            <summary>{t('mesh.side.label')}</summary>
            <p class="muted small">{t('mesh.side.text')}</p>
            <InstallCard feature="vxlan" />
          </details>
        {:else}
          <Toggle
            label={t('mesh.side.label')}
            description={t('mesh.side.text')}
            checked={carried.length > 0}
            disabled={busy}
            onchange={(e) => void set(true, e.currentTarget.checked)}
          />
        {/if}
        {#if down.length}<Banner tone="warning" flat>
            {t('mesh.side.down', { networks: down.join(', ') })}
          </Banner>{/if}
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
    {#if s.role !== 'satellite' && s.role !== 'ap' && s.role !== 'switch'}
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
  summary {
    font-weight: 600;
    cursor: pointer;
  }
  code {
    display: block;
    margin: 6px 0;
    font-family: var(--font-mono);
    font-size: 12px;
    overflow-wrap: anywhere;
    padding: 8px 10px;
    border: 1px solid var(--border);
    border-radius: var(--radius-sm, 8px);
    background: var(--surface-2, transparent);
  }
</style>
