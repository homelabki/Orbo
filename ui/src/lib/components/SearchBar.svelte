<!--
  @component
  The top-bar search field (presentational). Shows the Ctrl K / ⌘K hint; the app opens the search palette (#19)
  from its focus/click and from the global shortcut.
-->
<script lang="ts">
  import type { HTMLInputAttributes } from 'svelte/elements';
  import { t } from '$i18n';
  import Icon from './Icon.svelte';

  interface Props extends Omit<HTMLInputAttributes, 'class' | 'value' | 'type'> {
    value?: string;
    /** Keyboard hint; defaults to ⌘K on Apple devices and Ctrl K elsewhere. `false` hides it. */
    shortcut?: string | false;
    class?: string;
  }

  let { value = $bindable(''), shortcut, placeholder, class: cls, ...rest }: Props = $props();

  const apple =
    typeof navigator !== 'undefined' && /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
  const hint = $derived(shortcut === false ? null : (shortcut ?? (apple ? '⌘K' : 'Ctrl K')));
</script>

<label class={['search', cls]}>
  <Icon name="search" />
  <input
    type="search"
    bind:value
    aria-label={t('search.label')}
    placeholder={placeholder ?? t('search.placeholder')}
    autocomplete="off"
    {...rest}
  />
  {#if hint}<kbd>{hint}</kbd>{/if}
</label>

<style>
  .search {
    display: flex;
    align-items: center;
    gap: var(--space-2);
    height: var(--control-md);
    padding: 0 12px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    color: var(--ink-muted);
    min-width: 0;
    cursor: text;
  }
  .search:focus-within {
    border-color: var(--accent);
    box-shadow: 0 0 0 1px var(--accent);
  }
  input {
    flex: 1;
    min-width: 0;
    height: 100%;
    padding: 0;
    border: 0;
    background: transparent;
    font: inherit;
    color: var(--ink);
    outline: none;
    text-overflow: ellipsis;
  }
  input::placeholder {
    color: var(--ink-muted);
  }
  input::-webkit-search-cancel-button {
    display: none;
  }
  kbd {
    font-family: var(--font-sans);
    font-size: 11px;
    line-height: 16px;
    padding: 1px 6px;
    border: 1px solid var(--border);
    border-radius: var(--radius-sm);
    background: var(--surface);
    color: var(--ink-muted);
    white-space: nowrap;
  }
  @media (pointer: coarse) {
    .search {
      height: var(--control-lg);
    }
    input {
      font-size: 16px;
    }
    kbd {
      display: none;
    }
  }
</style>
