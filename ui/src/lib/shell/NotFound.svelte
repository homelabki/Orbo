<!--
  @component
  Content for an unknown address (404, back to the dashboard).
-->
<script lang="ts">
  import { t } from '$i18n';
  import { href } from '$lib/router.svelte';
  import Button from '$lib/components/Button.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
</script>

<div class="wrap">
  <EmptyState icon="search" title={t('route.notFound.title')} body={t('route.notFound.body')}>
    {#snippet action()}
      <Button href={href('/')} variant="primary" icon="dashboard">{t('route.notFound.home')}</Button>
    {/snippet}
  </EmptyState>
</div>

<style>
  .wrap {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
</style>
