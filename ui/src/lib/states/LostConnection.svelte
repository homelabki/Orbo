<!--
  @component
  Full-width banner under the top bar while the router cannot be reached: counts down to the next attempt,
  offers Retry now, and disappears as soon as any call gets an answer. Renders nothing while connected.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import { connection as globalConnection, type Connection } from './connection.svelte';

  interface Props {
    connection?: Connection;
    /** Adds the note that an applied change rolls back by itself. */
    applyNote?: boolean;
    class?: string;
  }

  let { connection = globalConnection, applyNote = false, class: cls }: Props = $props();
</script>

{#if connection.lost}
  <div class={['lost', cls]}>
    <Banner flat tone="warning" icon="refresh" title={t('connection.lost')}>
      <!-- The countdown ticks every second: keep it out of the live region, announce one stable line. -->
      <span aria-hidden="true">
        {connection.nextIn > 0
          ? t('connection.countdown', { n: connection.nextIn })
          : t('connection.reconnecting')}
      </span>
      <span class="sr-only">{t('connection.reconnecting')}</span>
      {#if applyNote}<span class="note">{t('connection.applyNote')}</span>{/if}
      {#snippet actions()}
        <Button size="sm" onclick={() => connection.retryNow()} disabled={connection.probing}>
          {t('connection.retry')}
        </Button>
      {/snippet}
    </Banner>
  </div>
{/if}

<style>
  .note {
    display: block;
    color: var(--ink-muted);
    font-size: 13px;
  }
</style>
