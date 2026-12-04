<!--
  @component
  The "root" button at the right of the top bar. Opens a small panel (disclosure, not an ARIA menu) with the
  theme switch and Log out. Esc or a click outside closes it and returns focus to the button.
-->
<script lang="ts">
  import { t } from '$i18n';
  import { access } from '$lib/access.svelte'; // accounts (#257)
  import Icon from '$lib/components/Icon.svelte';
  import AccountPanel from './AccountPanel.svelte';

  interface Props {
    onLogout: () => void;
  }

  let { onLogout }: Props = $props();

  let open = $state(false);
  let root: HTMLElement | undefined = $state();
  let button: HTMLButtonElement | undefined = $state();
  const uid = $props.id();

  function close(refocus = true) {
    open = false;
    if (refocus) button?.focus();
  }

  function onkeydown(e: KeyboardEvent) {
    if (e.key === 'Escape' && open) {
      e.stopPropagation();
      close();
    }
  }

  function onpointerdown(e: PointerEvent) {
    if (open && root && !root.contains(e.target as Node)) close(false);
  }

  function onfocusout(e: FocusEvent) {
    if (open && root && e.relatedTarget && !root.contains(e.relatedTarget as Node)) open = false;
  }
</script>

<svelte:window {onpointerdown} {onkeydown} />

<div class="account" bind:this={root} {onfocusout}>
  <button
    bind:this={button}
    type="button"
    class="trigger"
    aria-expanded={open}
    aria-controls="{uid}-panel"
    onclick={() => (open = !open)}
  >
    <Icon name="user" />
    <span>{access.username}</span>
    <span class="sr-only">{t('shell.account')}</span>
    <Icon name="chevron-down" size={14} />
  </button>
  {#if open}
    <div class="pop" id="{uid}-panel">
      <AccountPanel
        onLogout={() => {
          open = false;
          onLogout();
        }}
      />
    </div>
  {/if}
</div>

<style>
  .account {
    position: relative;
  }
  .trigger {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    height: var(--control-md);
    padding: 0 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    color: var(--ink);
    font: inherit;
    font-weight: 600;
    cursor: pointer;
  }
  .trigger:hover,
  .trigger[aria-expanded='true'] {
    background: var(--surface-sunken);
  }
  .pop {
    position: absolute;
    top: calc(100% + 6px);
    right: 0;
    z-index: 40;
    width: 280px;
    padding: 14px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-overlay);
  }
</style>
