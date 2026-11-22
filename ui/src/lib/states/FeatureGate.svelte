<!--
  @component
  Wraps UI that needs an optional package. Shows `children` when the feature is installed, and the
  InstallCard when `orbo.packages features` says it is missing. A missing package never fails a screen:
  if the feature list itself cannot be read, the children render and handle their own errors.
  While the list loads, `loading` renders (default: a card skeleton).

    <FeatureGate feature="mwan3"><DualWanSettings /></FeatureGate>
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import type { FeatureId } from '$api';
  import { t } from '$i18n';
  import { features as globalFeatures, type FeatureStore } from './features.svelte';
  import InstallCard from './InstallCard.svelte';
  import LoadingSkeleton from './LoadingSkeleton.svelte';

  interface Props {
    feature: FeatureId;
    store?: FeatureStore;
    learnMore?: string | null;
    loading?: Snippet;
    children: Snippet;
  }

  let { feature, store = globalFeatures, learnMore, loading, children }: Props = $props();

  $effect(() => {
    void store.ensure();
  });

  const info = $derived(store.get(feature));
  // Unknown to the router (older plugin) or list unreadable: assume present, never block the screen.
  const missing = $derived(info ? !info.installed : false);
</script>

{#if !store.loaded}
  {#if loading}
    {@render loading()}
  {:else}
    <LoadingSkeleton shape="card" what={t(`feature.${feature}.name`)} />
  {/if}
{:else if missing}
  <InstallCard {feature} {store} {learnMore} />
{:else}
  {@render children()}
{/if}
