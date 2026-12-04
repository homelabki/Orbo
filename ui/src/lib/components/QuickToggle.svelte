<!--
  @component
  A large dashboard tile: icon, title, status line and a big switch. At most four on the dashboard.
  Pass `action` (for example an "Install" button) to show it in place of the switch when the feature's
  package is missing.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import type { HTMLInputAttributes } from 'svelte/elements';
  import type { IconName } from '$lib/icons';
  import Icon from './Icon.svelte';
  import Switch from './Switch.svelte';

  interface Props extends Omit<HTMLInputAttributes, 'class' | 'size' | 'type' | 'title'> {
    title: string;
    subtitle?: string;
    icon?: IconName;
    tone?: 'info' | 'success' | 'warning' | 'iot';
    checked?: boolean;
    /** accounts (#257): see Switch. */
    readonlyOk?: boolean;
    action?: Snippet;
    class?: string;
  }

  let {
    title,
    subtitle,
    icon = 'wifi',
    tone = 'info',
    checked = $bindable(false),
    action,
    class: cls,
    ...rest
  }: Props = $props();

  const uid = $props.id();
</script>

<svelte:element this={action ? 'div' : 'label'} class={['quick', tone, cls]}>
  <span class="ico"><Icon name={icon} size={22} strokeWidth={2} /></span>
  <span class="text">
    <span id="{uid}-title" class="title">{title}</span>
    {#if subtitle}<span id="{uid}-sub" class="sub">{subtitle}</span>{/if}
  </span>
  {#if action}
    {@render action()}
  {:else}
    <Switch
      bind:checked
      size="lg"
      aria-labelledby="{uid}-title"
      aria-describedby={subtitle ? `${uid}-sub` : undefined}
      {...rest}
    />
  {/if}
</svelte:element>

<style>
  .quick {
    display: flex;
    align-items: center;
    gap: 14px;
    padding: 16px 18px;
    min-height: 76px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-xl);
    box-shadow: var(--shadow-1);
    color: var(--ink);
  }
  label.quick {
    cursor: pointer;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: 14px;
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .info .ico {
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .success .ico {
    background: var(--success-tint);
    color: var(--success);
  }
  .warning .ico {
    background: var(--warning-tint);
    color: var(--warning);
  }
  .iot .ico {
    background: var(--surface-sunken);
    color: var(--role-iot);
  }
  .text {
    flex: 1;
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .title {
    font-size: 15px;
    font-weight: 600;
    line-height: 20px;
  }
  .sub {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
</style>
