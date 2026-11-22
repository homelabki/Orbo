<!--
  @component
  Flat banner under the top bar while changes are staged (board ApplyFlow › 1): how many, what they are (their
  labels), Discard and Review and apply. Nothing has changed on the router yet.
-->
<script lang="ts">
  import type { PendingChange } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import { summarize } from './format';

  interface Props {
    count: number;
    /** Staged changes with labels; null while loading. */
    changes: PendingChange[] | null;
    busy?: boolean;
    onDiscard?: () => void;
    onReview?: () => void;
  }

  let { count, changes, busy = false, onDiscard, onReview }: Props = $props();
</script>

<Banner flat tone="info" title={t(count === 1 ? 'apply.pending.one' : 'apply.pending.other', { n: count })}>
  {changes?.length ? summarize(changes) : ''}
  {#snippet actions()}
    <Button onclick={() => onDiscard?.()} disabled={busy}>{t('apply.discard')}</Button>
    <Button variant="primary" onclick={() => onReview?.()} disabled={busy}>{t('apply.review')}</Button>
  {/snippet}
</Banner>
