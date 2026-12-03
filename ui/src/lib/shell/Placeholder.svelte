<!--
  @component
  Content for a route without a screen: a nav item that is not built yet ("coming soon", with a way to do it
  in LuCI meanwhile) or an unknown address (404, back to the dashboard).
-->
<script lang="ts">
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import { loadLuci, luci } from '$lib/luci-status.svelte';
  import { href } from '$lib/router.svelte';
  import Button from '$lib/components/Button.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';

  interface Props {
    kind: 'soon' | 'not-found';
    /** Screen name, for "coming soon". */
    name?: string;
    icon?: IconName;
  }

  let { kind, name = '', icon }: Props = $props();
  // luci links (#222): offered only when LuCI is installed.
  $effect(() => {
    if (kind === 'soon') loadLuci();
  });
</script>

<div class="wrap">
  {#if kind === 'soon'}
    <EmptyState icon={icon ?? 'info'} title={t('route.soon.title', { name })} body={t('route.soon.body')}>
      {#snippet action()}
        {#if luci.installed}
          <Button href={luci.url} target="_blank" rel="noopener noreferrer" iconEnd="external">
            {t('route.soon.luci')}
          </Button>
        {/if}
      {/snippet}
    </EmptyState>
  {:else}
    <EmptyState icon="search" title={t('route.notFound.title')} body={t('route.notFound.body')}>
      {#snippet action()}
        <Button href={href('/')} variant="primary" icon="dashboard">{t('route.notFound.home')}</Button>
      {/snippet}
    </EmptyState>
  {/if}
</div>

<style>
  .wrap {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
</style>
