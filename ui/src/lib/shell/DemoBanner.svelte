<!--
  @component
  Demo build only: a strip above everything saying no real router is behind this page, with "Restart demo"
  (restores the fixtures and signs out). Signed in, it also offers "Try safe apply", which stages a harmless
  labelled Wi-Fi change so the apply flow can be tried.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';

  interface Props {
    onRestart: () => void;
    /** Shown while signed in. */
    onTryApply?: () => void;
  }

  let { onRestart, onTryApply }: Props = $props();
</script>

<div class="demo" role="region" aria-label={t('demo.label')}>
  <Icon name="info" />
  <p><strong>{t('demo.title')}</strong> <span class="body">{t('demo.body')}</span></p>
  {#if onTryApply}
    <Button size="sm" variant="ghost" icon="check" onclick={onTryApply}>{t('demo.tryApply')}</Button>
  {/if}
  <Button size="sm" variant="ghost" icon="refresh" onclick={onRestart}>{t('demo.restart')}</Button>
</div>

<style>
  :global(:root[data-demo='true']) {
    --demo-h: 48px;
  }
  .demo {
    position: sticky;
    top: 0;
    z-index: 35;
    display: flex;
    align-items: center;
    gap: 10px;
    height: var(--demo-h);
    padding: 0 12px 0 16px;
    background: var(--accent-tint);
    color: var(--accent-ink);
    border-bottom: 1px solid var(--border);
    font-size: 13px;
  }
  p {
    flex: 1;
    min-width: 0;
    margin: 0;
    line-height: 18px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .body {
    color: var(--ink);
  }
  @media (max-width: 639.98px) {
    .body {
      display: none;
    }
  }
</style>
