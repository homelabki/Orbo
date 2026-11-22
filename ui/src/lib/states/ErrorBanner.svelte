<!--
  @component
  A failed call, said plainly: what could not load, why, how to fix it, a Retry button and collapsible
  technical details (call, code, message, time). `what` names the thing ("the Wi-Fi status").
  `reassure` adds "Your network is probably still working" for read-only screens.
-->
<script lang="ts">
  import type { ApiError } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import { describeError, errorDetails } from './describe';

  interface Props {
    error: ApiError;
    what?: string;
    /** Shows Retry. */
    onRetry?: () => unknown;
    retrying?: boolean;
    at?: Date | null;
    reassure?: boolean;
    class?: string;
  }

  let { error, what, onRetry, retrying = false, at, reassure = false, class: cls }: Props = $props();

  const text = $derived(describeError(error, what));
</script>

<div class={['error', cls]}>
  <Banner tone="danger" title={text.title}>
    {text.reason}
    {text.fix}
    {#snippet actions()}
      {#if onRetry}
        <Button icon="refresh" onclick={() => onRetry?.()} disabled={retrying}>
          {retrying ? t('error.retrying') : t('error.retry')}
        </Button>
      {/if}
    {/snippet}
  </Banner>
  <div class="well">
    {#if reassure}
      <span class="calm">
        <strong>{t('error.stillWorking')}</strong>
        <span class="muted">{t('error.stillWorkingBody')}</span>
      </span>
    {/if}
    <details>
      <summary>{t('error.details')}</summary>
      <pre>{errorDetails(error, at ?? undefined)}</pre>
    </details>
  </div>
</div>

<style>
  .error {
    display: flex;
    flex-direction: column;
    gap: var(--space-3);
  }
  .well {
    display: flex;
    flex-direction: column;
    gap: var(--space-3);
    padding: 14px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .calm {
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
  }
  summary {
    display: flex;
    align-items: center;
    min-height: 24px;
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
    border-radius: var(--radius-sm);
  }
  summary::before {
    content: '▸';
    margin-right: 6px;
    color: var(--ink-muted);
  }
  details[open] summary::before {
    content: '▾';
  }
  summary::-webkit-details-marker {
    display: none;
  }
  summary:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  pre {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    font-size: 12px;
    line-height: 18px;
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
