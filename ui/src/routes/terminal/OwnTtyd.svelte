<!--
  @component
  #310: OpenWrt's ttyd is the one installed (feature `terminal`, `variant: 'stock'`): offers Orbo's build
  orbo-ttyd, which `orbo.packages install` adds next to it and `orbo.terminal open` then prefers.
  `broken`: the router says OpenWrt's ttyd cannot run here (libwebsockets 5, #271); otherwise it is
  shown after the terminal failed to start. Says so when orbo-ttyd is not in the router's feeds.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import { features as globalFeatures, type FeatureStore } from '$lib/states/features.svelte';

  interface Props {
    broken?: boolean;
    store?: FeatureStore;
  }

  let { broken = false, store = globalFeatures }: Props = $props();

  const own = $derived(store.get('terminal')?.own);
</script>

{#if own}
  <div class="own">
    <Banner
      tone={broken ? 'warning' : 'info'}
      title={broken ? t('terminal.own.brokenTitle') : t('terminal.own.failedTitle')}
    >
      {broken ? t('terminal.own.brokenBody') : t('terminal.own.failedBody')}
    </Banner>
    {#if own.available === false}
      <Banner tone="warning" title={t('terminal.own.unavailableTitle')}>
        {t('terminal.own.unavailable')}
      </Banner>
    {:else}
      <InstallCard feature="terminal" {store} learnMore={null} />
    {/if}
  </div>
{/if}

<style>
  .own {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
</style>
