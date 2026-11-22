<!--
  @component
  Everything safe apply shows under the top bar (shell `banner` slot), wired to the app-wide store: the lost
  connection banner, then one of the countdown (pinned under the top bar), the outcome of a reverted change set
  or the pending changes; plus the review dialog. The pill for the `status` slot is <ApplyPill />.
-->
<script lang="ts">
  import { tick } from 'svelte';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import LostConnection from '$lib/states/LostConnection.svelte';
  import { connection as globalConnection, type Connection } from '$lib/states/connection.svelte';
  import { describeError } from '$lib/states/describe';
  import { apply as globalStore, type ApplyStore } from './apply.svelte';
  import ApplyBanner from './ApplyBanner.svelte';
  import OutcomeBanner from './OutcomeBanner.svelte';
  import PendingBanner from './PendingBanner.svelte';
  import ReviewModal from './ReviewModal.svelte';

  interface Props {
    store?: ApplyStore;
    connection?: Connection;
  }

  let { store = globalStore, connection = globalConnection }: Props = $props();

  const phase = $derived(
    store.busy === 'apply' || store.state === 'applying'
      ? 'applying'
      : store.state === 'rolling-back'
        ? 'rolling-back'
        : 'confirming',
  );
  const actionError = $derived(
    store.error && store.error.action !== 'stage' && !(store.error.action === 'apply' && store.reviewOpen)
      ? store.error
      : null,
  );

  // Focus: the review dialog's trigger is gone once the countdown replaces the pending banner, so move focus to
  // Keep changes; when the countdown goes away, to the page. Only when focus was lost (on <body>).
  let prev = { active: false, keep: false };
  $effect(() => {
    const now = { active: store.active, keep: store.state === 'confirming' && !store.foreign };
    const toKeep = now.keep && !prev.keep;
    const toMain = !now.active && prev.active;
    prev = now;
    if (!toKeep && !toMain) return;
    void tick().then(() => {
      if (document.activeElement && document.activeElement !== document.body) return;
      if (toKeep) document.querySelector<HTMLElement>('[data-apply-keep]')?.focus();
      else document.getElementById('main')?.focus();
    });
  });
</script>

<!-- The router state once read (e2e waits for it before touching the session). -->
<span hidden data-apply-state={store.status?.state}></span>
<LostConnection {connection} applyNote={store.active} />

{#if store.active}
  <div class="pinned">
    <ApplyBanner
      {phase}
      secondsLeft={store.secondsLeft}
      total={store.timeout}
      checks={store.status?.checks ?? []}
      foreign={store.foreign}
      lost={connection.lost}
      busy={store.busy === 'keep' || store.busy === 'revert' ? store.busy : null}
      onKeep={store.keep}
      onRevert={store.revert}
    />
  </div>
{:else if store.outcome}
  <OutcomeBanner
    last={store.outcome}
    restored={store.outcome.restored && store.pending > 0}
    timeout={store.appliedTimeout}
    busy={store.busy !== null}
    onTryAgain={() => void store.apply(store.appliedTimeout)}
    onDiscard={store.discard}
    onDismiss={store.dismiss}
  />
{:else if store.pending > 0}
  <PendingBanner
    count={store.pending}
    changes={store.changes}
    busy={store.busy !== null}
    onDiscard={store.discard}
    onReview={store.openReview}
  />
{/if}

{#if actionError}
  <Banner flat tone="danger" title={t(`apply.error.${actionError.action}`)}>
    {actionError.error.kind === 'conflict' && actionError.action === 'apply'
      ? t('apply.conflict.apply')
      : `${describeError(actionError.error).reason} ${describeError(actionError.error).fix}`}
    {#snippet actions()}
      <Button onclick={() => (store.error = null)}>{t('common.dismiss')}</Button>
    {/snippet}
  </Banner>
{/if}

<ReviewModal
  open={store.reviewOpen && store.pending > 0}
  count={store.pending}
  changes={store.changes}
  timeout={store.appliedTimeout}
  busy={store.busy === 'apply'}
  error={store.error?.action === 'apply' ? store.error.error : null}
  onApply={() => void store.apply(store.appliedTimeout)}
  onClose={store.closeReview}
/>

<style>
  .pinned {
    position: sticky;
    top: calc(var(--demo-h, 0px) + var(--topbar-height));
    z-index: 25;
    padding: 12px 24px 0;
    background: linear-gradient(var(--bg) 70%, transparent);
  }
  @media (max-width: 639.98px) {
    .pinned {
      padding: 8px 12px 0;
    }
  }
</style>
