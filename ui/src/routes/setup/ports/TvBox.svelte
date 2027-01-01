<!--
  @component
  With a TV box port (#425): what to know before (experimental, what the box can reach) and, for Orange, the serial
  number of the Livebox, which the TV box is told. Shared by the wizard's Port roles step and the LAN screen.
-->
<script lang="ts">
  import type { TvService } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import TextField from '$lib/components/TextField.svelte';

  interface Props {
    provider: TvService['provider'];
    serial: string;
    error?: string;
  }

  let { provider, serial = $bindable(), error }: Props = $props();
</script>

<section aria-label={t('tv.title')}>
  <Banner tone="warning">
    <strong>{t(`tv.${provider}.experimental`)}</strong>
    <ul>
      <li>{t(`tv.${provider}.network`)}</li>
      <li>{t('tv.package')}</li>
      {#if provider === 'bouygues'}<li>{t('tv.bouygues.known')}</li>{/if}
      <li>{t(`tv.${provider}.restart`)}</li>
    </ul>
  </Banner>
  {#if provider === 'orange'}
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
  {/if}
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
