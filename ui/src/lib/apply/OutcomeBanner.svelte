<!--
  @component
  How the last change set ended when it did not stick (board ApplyFlow › 4, "Rolled back"): reverted, rolled
  back because nobody confirmed, or because a health check failed. When the router staged the changes again
  (`restored`), it offers Try again (apply them again) and Discard; otherwise only Dismiss.
-->
<script lang="ts">
  import type { ApplyStatus } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import { outcomeText } from './format';

  interface Props {
    last: NonNullable<ApplyStatus['last']>;
    restored: boolean;
    /** Rollback timeout of that apply, seconds. */
    timeout?: number;
    busy?: boolean;
    onTryAgain?: () => void;
    onDiscard?: () => void;
    onDismiss?: () => void;
  }

  let { last, restored, timeout = 60, busy = false, onTryAgain, onDiscard, onDismiss }: Props = $props();

  const text = $derived(outcomeText(last, timeout));
</script>

<Banner flat tone={text.tone} title={text.title}>
  {text.body}
  {#if restored}{t('apply.outcome.restored')}{/if}
  {#snippet actions()}
    {#if restored}
      <Button onclick={() => onDiscard?.()} disabled={busy}>{t('apply.discard')}</Button>
      <Button variant="primary" icon="refresh" onclick={() => onTryAgain?.()} disabled={busy}>
        {t('apply.tryAgain')}
      </Button>
    {:else}
      <Button onclick={() => onDismiss?.()}>{t('common.dismiss')}</Button>
    {/if}
  {/snippet}
</Banner>
