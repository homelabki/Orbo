<!--
  @component
  The "more" button of a peer row and its menu (menu button pattern): Enter / Space / ↓ opens it on the
  first item, ↑ ↓ Home End move, Esc and Tab close it, focus goes back to the button.
-->
<script lang="ts">
  import Icon from '$lib/components/Icon.svelte';

  interface Item {
    label: string;
    danger?: boolean;
    onselect: () => void;
  }

  interface Props {
    label: string;
    items: Item[];
  }

  let { label, items }: Props = $props();

  let open = $state(false);
  let root: HTMLElement | undefined = $state();
  let button: HTMLButtonElement | undefined = $state();
  const uid = $props.id();

  const entries = () => [...(root?.querySelectorAll<HTMLButtonElement>('[role="menuitem"]') ?? [])];

  function show(at: 'first' | 'last' = 'first') {
    open = true;
    queueMicrotask(() => {
      const all = entries();
      (at === 'first' ? all[0] : all.at(-1))?.focus();
    });
  }

  function close(refocus = true) {
    open = false;
    if (refocus) button?.focus();
  }

  function onbuttonkey(e: KeyboardEvent) {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      show(e.key === 'ArrowDown' ? 'first' : 'last');
    }
  }

  function onmenukey(e: KeyboardEvent) {
    const all = entries();
    const i = all.indexOf(document.activeElement as HTMLButtonElement);
    const go = (n: number) => {
      e.preventDefault();
      all[(n + all.length) % all.length]?.focus();
    };
    if (e.key === 'ArrowDown') go(i + 1);
    else if (e.key === 'ArrowUp') go(i - 1);
    else if (e.key === 'Home') go(0);
    else if (e.key === 'End') go(all.length - 1);
    else if (e.key === 'Escape') {
      e.preventDefault();
      e.stopPropagation();
      close();
    } else if (e.key === 'Tab') close(false);
  }

  function onpointerdown(e: PointerEvent) {
    if (open && root && !root.contains(e.target as Node)) close(false);
  }

  function pick(item: Item) {
    close();
    item.onselect();
  }
</script>

<svelte:window {onpointerdown} />

<div class="more" bind:this={root}>
  <button
    bind:this={button}
    type="button"
    class="trigger"
    aria-label={label}
    aria-haspopup="menu"
    aria-expanded={open}
    aria-controls={open ? `${uid}-menu` : undefined}
    onclick={() => (open ? close() : show())}
    onkeydown={onbuttonkey}
  >
    <Icon name="more" size={16} />
  </button>
  {#if open}
    <div class="menu" role="menu" id="{uid}-menu" aria-label={label} tabindex="-1" onkeydown={onmenukey}>
      {#each items as item (item.label)}
        <button
          type="button"
          role="menuitem"
          tabindex="-1"
          class={[item.danger && 'danger']}
          onclick={() => pick(item)}
        >
          {item.label}
        </button>
      {/each}
    </div>
  {/if}
</div>

<style>
  .more {
    position: relative;
    display: inline-flex;
  }
  .trigger {
    width: 32px;
    height: 32px;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    color: var(--ink);
    cursor: pointer;
  }
  .trigger:hover,
  .trigger[aria-expanded='true'] {
    background: var(--surface-sunken);
    color: var(--ink);
  }
  .menu {
    position: absolute;
    right: 0;
    top: calc(100% + 4px);
    z-index: 20;
    min-width: 168px;
    display: flex;
    flex-direction: column;
    padding: 4px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    box-shadow: var(--shadow-overlay);
  }
  [role='menuitem'] {
    min-height: 36px;
    padding: 0 12px;
    border: 0;
    border-radius: 6px;
    background: transparent;
    font: inherit;
    font-size: 13px;
    color: var(--ink);
    text-align: left;
    cursor: pointer;
  }
  [role='menuitem']:hover,
  [role='menuitem']:focus-visible {
    background: var(--surface-sunken);
    outline: none;
  }
  /* The keyboard focus needs more than a faint background change (WCAG 2.4.7, #71). */
  [role='menuitem']:focus-visible {
    box-shadow: inset 0 0 0 2px var(--focus-ring);
  }
  .danger {
    color: var(--danger);
  }
  @media (pointer: coarse) {
    .trigger,
    [role='menuitem'] {
      min-height: var(--touch-target);
    }
    .trigger {
      width: var(--touch-target);
      height: var(--touch-target);
    }
  }
</style>
