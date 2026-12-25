<!--
  @component
  mesh (#250): make this router a satellite of another Orbo router. The main router's pairing code (Wi-Fi ›
  Satellites on that router), the backhaul (Wi-Fi mesh or a cable into a LAN port), what changes, and the
  install card of the mesh Wi-Fi package (install space check) while a wireless backhaul needs it. Used by
  the setup wizard's Internet step and the Internet screen.
-->
<script lang="ts">
  import type { MeshBackhaul, MeshSatellitePlan } from '$api';
  import { t } from '$i18n';
  import Segmented from '$lib/components/Segmented.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { features as globalFeatures, type FeatureStore } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import { carriesSide } from './mesh';

  interface Props {
    value: MeshSatellitePlan;
    onChange: (v: MeshSatellitePlan) => void;
    /** Error of the code field (already translated). */
    error?: string;
    /** Error of the backhaul choice (already translated). */
    backhaulError?: string;
    id?: string;
    store?: FeatureStore;
  }

  let { value, onChange, error, backhaulError, id, store = globalFeatures }: Props = $props();

  $effect(() => {
    void store.ensure();
  });
  const missing = $derived(value.backhaul === 'wireless' && store.get('mesh')?.installed === false);
  // Guest and Smart home over the mesh link (#367)
  const noVxlan = $derived(carriesSide(value) && store.get('vxlan')?.installed === false);
  const BACKHAULS: MeshBackhaul[] = ['wireless', 'wired'];
</script>

<div class="form">
  <TextField
    {id}
    label={t('mesh.form.code')}
    hint={t('mesh.form.codeHint')}
    value={value.code}
    oninput={(e: Event) => onChange({ ...value, code: (e.currentTarget as HTMLInputElement).value })}
    {error}
    mono
    autocomplete="off"
    spellcheck="false"
  />
  <Segmented
    label={t('mesh.form.backhaul')}
    options={BACKHAULS.map((b) => ({ value: b, label: t(`mesh.backhaul.${b}`) }))}
    value={value.backhaul}
    onchange={(b) => onChange({ ...value, backhaul: b })}
  />
  <p class="muted">{t(`mesh.backhaul.${value.backhaul}.text`)}</p>
  {#if backhaulError}<span class="error" role="alert">{backhaulError}</span>{/if}
  <p class="muted">{t('mesh.form.what')}</p>
  {#if missing}
    <InstallCard feature="mesh" {store} />
  {:else if noVxlan}
    <InstallCard feature="vxlan" {store} />
  {/if}
</div>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  p {
    margin: 0;
    font-size: 13px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .error {
    font-size: 12px;
    color: var(--danger-ink, var(--danger));
  }
</style>
