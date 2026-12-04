<!--
  @component
  Triggers an action; label it with what happens ("Keep changes"). One `primary` per view.
  `href` renders a link. With `iconOnly`, the children become the visually hidden accessible name
  (or pass `aria-label`). `sm` is desktop-only; on touch screens every size grows to the 44 px target.
  accounts (#257): a `primary` or `danger` button (a change) is disabled for a read-only account,
  unless `readonlyOk` (it changes nothing on the router: Done, Close…). Links are never disabled.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import type { HTMLAnchorAttributes, HTMLButtonAttributes } from 'svelte/elements';
  import type { IconName } from '$lib/icons';
  import { readOnly } from '$lib/access.svelte';
  import Icon from './Icon.svelte';

  interface Props extends Omit<HTMLButtonAttributes, 'class'> {
    variant?: 'primary' | 'secondary' | 'ghost' | 'danger' | 'danger-quiet';
    size?: 'sm' | 'md' | 'lg';
    icon?: IconName;
    iconEnd?: IconName;
    iconOnly?: boolean;
    href?: string;
    /** With `href`: open in a new tab (`_blank`, with `rel="noopener noreferrer"`). */
    target?: HTMLAnchorAttributes['target'];
    rel?: string;
    class?: string;
    children?: Snippet;
    /** Stays usable for a read-only account (#257). */
    readonlyOk?: boolean;
  }

  let {
    variant = 'secondary',
    size = 'md',
    icon,
    iconEnd,
    iconOnly = false,
    href,
    type = 'button',
    class: cls,
    children,
    readonlyOk = false,
    disabled,
    ...rest
  }: Props = $props();

  const locked = $derived(!readonlyOk && (variant === 'primary' || variant === 'danger') && readOnly());

  const classes = $derived(['btn', variant, size, iconOnly && 'icon-only', cls]);
  const iconSize = $derived(size === 'lg' ? 18 : 16);
</script>

{#snippet content()}
  {#if icon}<Icon name={icon} size={iconSize} />{/if}
  {#if iconOnly}
    {#if children}<span class="sr-only">{@render children()}</span>{/if}
  {:else}
    {@render children?.()}
  {/if}
  {#if iconEnd && !iconOnly}<Icon name={iconEnd} size={iconSize} />{/if}
{/snippet}

{#if href}
  <a {href} class={classes} {...rest as HTMLAnchorAttributes}>{@render content()}</a>
{:else}
  <button {type} class={classes} {...rest} disabled={disabled || locked}>{@render content()}</button>
{/if}

<style>
  .btn {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: var(--space-2);
    height: var(--control-md);
    padding: 0 16px;
    border-radius: var(--radius-md);
    border: 1px solid transparent;
    font: inherit;
    font-weight: 600;
    font-size: 14px;
    line-height: 20px;
    cursor: pointer;
    white-space: nowrap;
    text-decoration: none;
  }
  .sm {
    height: var(--control-sm);
    padding: 0 12px;
    font-size: 13px;
  }
  .lg {
    height: var(--control-lg);
    padding: 0 22px;
    font-size: 15px;
  }
  .icon-only {
    width: var(--control-md);
    padding: 0;
  }
  .sm.icon-only {
    width: var(--control-sm);
  }
  .lg.icon-only {
    width: var(--control-lg);
  }
  .primary {
    background: var(--accent);
    color: var(--on-accent);
  }
  .primary:hover {
    background: var(--accent-hover);
  }
  .secondary {
    background: var(--surface);
    color: var(--ink);
    border-color: var(--border);
  }
  .secondary:hover {
    background: var(--surface-sunken);
  }
  .ghost {
    background: transparent;
    color: var(--accent);
  }
  .ghost:hover {
    background: var(--accent-tint);
  }
  .danger {
    background: var(--danger);
    color: var(--on-danger);
  }
  .danger:hover {
    filter: brightness(0.92);
  }
  .danger-quiet {
    background: transparent;
    color: var(--danger);
    border-color: var(--danger);
  }
  .danger-quiet:hover {
    background: var(--danger-tint);
  }
  .btn:disabled {
    opacity: 0.5;
    cursor: not-allowed;
    filter: none;
  }
  @media (pointer: coarse) {
    .btn {
      min-height: var(--touch-target);
      min-width: var(--touch-target);
    }
  }
</style>
