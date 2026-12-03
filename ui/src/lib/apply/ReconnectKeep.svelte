<!--
  @component
  reconnect token (#237): opened from a reconnect link (`api/handoff.ts`), this tab holds a one-time token for
  the change set waiting for Keep. Keep or Revert it here, signed in or not; anything else needs a sign-in.
-->
<script lang="ts">
  import { backend } from '$api';
  import { dropReconnect, reconnectToken } from '$api/handoff';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';

  let { onDone }: { onDone?: () => void } = $props();

  let token = $state(reconnectToken());
  let busy: 'keep' | 'revert' | null = $state(null);
  let done: 'kept' | 'reverted' | 'failed' | null = $state(null);

  async function act(action: 'keep' | 'revert') {
    if (!token || busy) return;
    busy = action;
    const r = await backend.apply.reconnect(token, action);
    busy = null;
    // A refused token is gone on the router too; a network error can be tried again.
    if (!r.ok && (r.error.kind === 'network' || r.error.kind === 'timeout')) return;
    dropReconnect();
    token = null;
    done = r.ok ? (action === 'keep' ? 'kept' : 'reverted') : 'failed';
    onDone?.();
  }
</script>

{#if token || done}
  <div class="reconnect">
    {#if token}
      <Banner tone="warning" title={t('reconnect.title')}>
        {t('reconnect.body')}
        {#snippet actions()}
          <Button variant="primary" disabled={!!busy} onclick={() => void act('keep')}>
            {t('apply.keep')}
          </Button>
          <Button disabled={!!busy} onclick={() => void act('revert')}>{t('apply.revert')}</Button>
        {/snippet}
      </Banner>
    {:else}
      <Banner tone={done === 'failed' ? 'danger' : 'success'}>
        {t(
          done === 'kept'
            ? 'reconnect.kept'
            : done === 'reverted'
              ? 'reconnect.reverted'
              : 'reconnect.failed',
        )}
      </Banner>
    {/if}
  </div>
{/if}

<style>
  .reconnect {
    max-width: 720px;
    margin: 16px auto 0;
    padding: 0 16px;
  }
</style>
