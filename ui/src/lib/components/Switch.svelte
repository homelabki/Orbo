<!--
  @component
  The bare switch control used by Toggle and QuickToggle: a native checkbox with role="switch".
  Give it an accessible name (wrap it in a <label> or pass aria-label).
  accounts (#257): turned off for a read-only account (every switch changes the router), unless
  `readonlyOk` (a setting kept in this browser only).
-->
<script lang="ts">
  import type { HTMLInputAttributes } from 'svelte/elements';
  import { readOnly } from '$lib/access.svelte';

  interface Props extends Omit<HTMLInputAttributes, 'class' | 'size' | 'type'> {
    checked?: boolean;
    size?: 'md' | 'lg';
    /** Stays usable for a read-only account (#257): the switch changes nothing on the router. */
    readonlyOk?: boolean;
  }

  let { checked = $bindable(false), size = 'md', readonlyOk = false, disabled, ...rest }: Props = $props();
</script>

<input
  type="checkbox"
  role="switch"
  class={['switch', size === 'lg' && 'lg']}
  bind:checked
  {...rest}
  disabled={disabled || (!readonlyOk && readOnly())}
/>

<style>
  .switch {
    appearance: none;
    margin: 0;
    flex-shrink: 0;
    position: relative;
    width: 44px;
    height: 26px;
    border-radius: var(--radius-pill);
    background: var(--surface);
    border: 2px solid var(--border-strong);
    cursor: inherit;
    transition: background 0.15s;
  }
  .switch::after {
    content: '';
    position: absolute;
    top: 2px;
    left: 2px;
    width: 18px;
    height: 18px;
    border-radius: 99px;
    background: var(--border-strong);
    transition: transform 0.15s;
  }
  .switch:checked {
    background: var(--accent);
    border-color: var(--accent);
  }
  .switch:checked::after {
    transform: translateX(18px);
    background: var(--on-accent);
  }
  .lg {
    width: 54px;
    height: 32px;
  }
  .lg::after {
    width: 24px;
    height: 24px;
  }
  .lg:checked::after {
    transform: translateX(22px);
  }
  @media (prefers-reduced-motion: reduce) {
    .switch,
    .switch::after {
      transition: none;
    }
  }
</style>
