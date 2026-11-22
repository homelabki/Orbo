<!--
  @component
  An inline message about the screen or the router: pending changes, a warning before a risky choice, an error
  with its fix. `flat` makes it full-width under the top bar (pending changes). Danger banners are announced
  as alerts, the rest as status.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import type { IconName } from '$lib/icons';
  import Icon from './Icon.svelte';

  interface Props {
    tone?: 'info' | 'success' | 'warning' | 'danger';
    title?: string;
    icon?: IconName;
    flat?: boolean;
    actions?: Snippet;
    class?: string;
    children?: Snippet;
  }

  let { tone = 'info', title, icon, flat = false, actions, class: cls, children }: Props = $props();

  const TONE_ICON: Record<string, IconName> = {
    info: 'info',
    success: 'check',
    warning: 'alert',
    danger: 'alert',
  };
</script>

<div class={['banner', tone, flat && 'flat', cls]} role={tone === 'danger' ? 'alert' : 'status'}>
  <span class="ico"><Icon name={icon ?? TONE_ICON[tone]!} size={18} strokeWidth={2} /></span>
  <div class="body">
    {#if title}<span class="title">{title}</span>{/if}{@render children?.()}
  </div>
  {#if actions}<div class="actions">{@render actions()}</div>{/if}
</div>

<style>
  .banner {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: var(--space-3);
    padding: 12px 16px;
    border-radius: var(--radius-lg);
    border: 1px solid transparent;
  }
  .ico {
    display: inline-flex;
    align-self: flex-start;
    padding-top: 1px;
  }
  .body {
    flex: 1 1 260px;
    min-width: 0;
    line-height: 20px;
    color: var(--ink);
  }
  .title {
    font-weight: 600;
    margin-right: 0.3em;
  }
  .actions {
    display: flex;
    gap: var(--space-2);
    flex-wrap: wrap;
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
  .flat {
    border-radius: 0;
  }
</style>
