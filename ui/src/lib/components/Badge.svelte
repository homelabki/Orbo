<!--
  @component
  A short status word with a tone (Online, Standby, Offline, New). The word carries the meaning; the color repeats it.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';

  interface Props {
    tone?: 'neutral' | 'info' | 'success' | 'warning' | 'danger';
    dot?: boolean;
    class?: string;
    children: Snippet;
  }

  let { tone = 'neutral', dot = true, class: cls, children }: Props = $props();
</script>

<span class={['badge', tone, cls]}>
  {#if dot && tone !== 'neutral'}<span class="dot" aria-hidden="true"></span>{/if}
  {@render children()}
</span>

<style>
  .badge {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    height: 22px;
    padding: 0 8px;
    border-radius: var(--radius-pill);
    font-size: 12px;
    font-weight: 600;
    line-height: 16px;
    white-space: nowrap;
  }
  .dot {
    width: 7px;
    height: 7px;
    border-radius: 99px;
    background: currentColor;
  }
  .neutral {
    background: var(--surface-sunken);
    color: var(--ink-muted);
  }
  .info {
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .success {
    background: var(--success-tint);
    color: var(--success);
  }
  .warning {
    background: var(--warning-tint);
    color: var(--warning);
  }
  .danger {
    background: var(--danger-tint);
    color: var(--danger);
  }
</style>
