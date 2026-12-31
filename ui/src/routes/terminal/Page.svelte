<!--
  @component
  Terminal (#202): a root shell on the router in the page, through ttyd (optional feature `terminal`,
  its install card when missing). Opening the screen starts a one-shot ttyd for this browser
  (`orbo.terminal open`: LAN only, a secret path, one client); leaving it or Close stops it.
  #310: with OpenWrt's ttyd, Install orbo-ttyd above the terminal, or instead of it where it cannot run.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import Terminal from './Terminal.svelte';
</script>

<Banner tone="warning" title={t('terminal.warnTitle')}>{t('terminal.warn')}</Banner>

<FeatureGate feature="terminal" learnMore="https://github.com/tsl0922/ttyd">
  {const own = $derived(features.get('terminal'))}
  <!-- #310: OpenWrt's ttyd: offer Orbo's build; where it cannot run (libwebsockets 5), instead of the terminal. -->
  {#if own?.own}<InstallCard feature="terminal" learnMore={null} />{/if}
  {#if !own?.stock_broken}<Terminal />{/if}
</FeatureGate>
