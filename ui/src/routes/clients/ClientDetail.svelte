<!--
  @component
  One device (#39). Until its screen lands, a link back to the list.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import { href } from '$lib/router.svelte';
  import { shell } from '$lib/shell/state.svelte';

  let { mac }: { mac: string } = $props();
  $effect(() => {
    shell.title = mac;
  });
</script>

<EmptyState icon="clients" title={mac} body={t('clients.detail.soon')}>
  {#snippet action()}
    <Button href={href('/clients')}>{t('clients.detail.back')}</Button>
  {/snippet}
</EmptyState>
