<!--
  @component
  A short confirmation after an action completes ("Saved", "Device renamed"). Never for something the user must
  act on: use a Banner. Usually shown through `toast()` and <ToastRegion />, which add timing and placement.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Button from './Button.svelte';
  import Icon from './Icon.svelte';

  interface Props {
    title: string;
    tone?: 'success' | 'info' | 'warning' | 'danger';
    /** One line of detail. */
    body?: string;
    action?: Snippet;
    onDismiss?: () => void;
    /** `status` by default; ToastRegion passes null because the region itself is the live region. */
    role?: 'status' | null;
    class?: string;
  }

  let { title, tone = 'success', body, action, onDismiss, role = 'status', class: cls }: Props = $props();

  const TONE_ICON: Record<string, IconName> = {
    info: 'info',
    success: 'check',
    warning: 'alert',
    danger: 'alert',
  };
</script>

<div class={['toast', cls]} {role}>
  <span class={['ico', tone]}><Icon name={TONE_ICON[tone]!} size={18} strokeWidth={2.2} /></span>
  <div class="body">
    <div class="title">{title}</div>
    {#if body}<div class="detail">{body}</div>{/if}
  </div>
  {@render action?.()}
  {#if onDismiss}
    <Button variant="ghost" size="sm" iconOnly icon="close" onclick={onDismiss}>{t('common.dismiss')}</Button>
  {/if}
</div>

<style>
  .toast {
    display: flex;
    align-items: flex-start;
    gap: 12px;
    width: 100%;
    max-width: 380px;
    padding: 14px 16px;
    background: var(--surface-raised);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-overlay);
    color: var(--ink);
  }
  .ico {
    display: inline-flex;
    padding-top: 1px;
  }
  .body {
    flex: 1;
    min-width: 0;
    align-self: center;
  }
  .title {
    font-weight: 600;
  }
  .detail {
    color: var(--ink-muted);
    font-size: 13px;
  }
  .success {
    color: var(--success);
  }
  .info {
    color: var(--accent);
  }
  .warning {
    color: var(--warning);
  }
  .danger {
    color: var(--danger);
  }
</style>
