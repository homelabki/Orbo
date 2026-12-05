<!--
  @component
  Terminal (#202): a root shell on the router in the page, through ttyd (optional feature `terminal`,
  its install card when missing). Opening the screen starts a one-shot ttyd for this browser
  (`orbo.terminal open`: LAN only, a secret path, one client); leaving it or Close stops it.
  #310: with OpenWrt's ttyd where it cannot run (libwebsockets 5), Install orbo-ttyd comes first.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import Terminal from './Terminal.svelte';

  const info = $derived(features.get('terminal'));
</script>

<Banner tone="warning" title={t('terminal.warnTitle')}>{t('terminal.warn')}</Banner>

<FeatureGate feature="terminal" learnMore="https://github.com/tsl0922/ttyd">
  {#if info?.stock_broken && info.own}
    <InstallCard feature="terminal" learnMore={null} />
  {:else}
    <Terminal />
  {/if}
</FeatureGate>
