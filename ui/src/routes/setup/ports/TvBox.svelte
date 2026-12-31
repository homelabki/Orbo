<!--
  @component
  With a TV box port (#425): what to know before (experimental, what the box can reach) and the serial number of the
  provider's own router, which the TV box is told. Shared by the wizard's Port roles step and the LAN screen.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import TextField from '$lib/components/TextField.svelte';

  interface Props {
    serial: string;
    error?: string;
  }

  let { serial = $bindable(), error }: Props = $props();
</script>

<section aria-label={t('tv.title')}>
  <Banner tone="warning" title={t('tv.title')}>
    <strong>{t('tv.experimental')}</strong>
    <ul>
      <li>{t('tv.network')}</li>
      <li>{t('tv.package')}</li>
      <li>{t('tv.restart')}</li>
    </ul>
  </Banner>
  <TextField
    label={t('tv.serial')}
    hint={t('tv.serialHint')}
    {error}
    bind:value={serial}
    autocomplete="off"
    autocapitalize="characters"
    spellcheck="false"
    maxlength={32}
    mono
  />
</section>

<style>
  section {
    display: grid;
    gap: 12px;
  }
  ul {
    margin: 6px 0 0;
    padding-left: 18px;
    list-style: disc;
  }
</style>
