<!--
  @component
  Terminal (#202): a root shell on the router in the page, through ttyd (optional feature `terminal`,
  its install card when missing). Opening the screen starts a one-shot ttyd for this browser
  (`orbo.terminal open`: LAN only, a secret path, one client); leaving it or Close stops it.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import Terminal from './Terminal.svelte';
</script>

<Banner tone="warning" title={t('terminal.warnTitle')}>{t('terminal.warn')}</Banner>

<FeatureGate feature="terminal" learnMore="https://github.com/tsl0922/ttyd">
  <Terminal />
</FeatureGate>
