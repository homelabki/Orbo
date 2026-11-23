<!--
  Searchable time zone picker for the system step (#33): a combobox over the router's zoneinfo list
  (hundreds of zones, too many for a native select). Type to filter ("new york", "paris"), arrows to move,
  Enter to pick, Escape to put the field back. Follows the ARIA combobox pattern (list autocomplete).
-->
<script lang="ts">
  import type { TimeZone } from '$api';
  import { t } from '$i18n';
  import Icon from '$lib/components/Icon.svelte';
  import { searchZones, zoneLabel } from './zones';

  interface Props {
    label: string;
    zones: TimeZone[];
    value: string;
    onPick: (name: string) => void;
    hint?: string;
    error?: string;
    disabled?: boolean;
  }

  let { label, zones, value, onPick, hint, error, disabled = false }: Props = $props();

  const MAX = 80;
  const uid = $props.id();
  let open = $state(false);
  let query = $state<string | null>(null); // null: showing the picked zone
  let active = $state(0);
  let list: HTMLUListElement | undefined = $state();

  const text = $derived(query ?? zoneLabel(value));
  const results = $derived(searchZones(zones, query ?? '').slice(0, MAX));

  function show() {
    if (disabled) return;
    open = true;
    const i = results.findIndex((z) => z.name === value);
    active = Math.max(0, i);
    scrollActive();
  }
  function close() {
    open = false;
    query = null;
  }
  function pick(z: TimeZone | undefined) {
    if (z) onPick(z.name);
    close();
  }
  function scrollActive() {
    queueMicrotask(() =>
      list?.querySelector(`#${CSS.escape(`${uid}-o${active}`)}`)?.scrollIntoView?.({ block: 'nearest' }),
    );
  }
  function move(by: number) {
    if (!open) return show();
    if (!results.length) return;
    active = (active + by + results.length) % results.length;
    scrollActive();
  }

  function onkeydown(e: KeyboardEvent) {
    switch (e.key) {
      case 'ArrowDown':
        e.preventDefault();
        move(1);
        break;
      case 'ArrowUp':
        e.preventDefault();
        move(-1);
        break;
      case 'Home':
      case 'End':
        if (!open || !results.length) return;
        e.preventDefault();
        active = e.key === 'Home' ? 0 : results.length - 1;
        scrollActive();
        break;
      case 'Enter':
        if (!open) return;
        e.preventDefault();
        pick(results[active]);
        break;
      case 'Escape':
        if (!open && query === null) return;
        e.preventDefault();
        close();
        break;
    }
  }
</script>

<div class="field">
  <label class="label" for="{uid}-input">{label}</label>
  <div class="anchor">
    <div class={['input', error && 'invalid']}>
      <Icon name="search" />
      <input
        id="{uid}-input"
        role="combobox"
        autocomplete="off"
        autocapitalize="off"
        spellcheck="false"
        aria-autocomplete="list"
        aria-expanded={open}
        aria-controls="{uid}-list"
        aria-activedescendant={open && results.length ? `${uid}-o${active}` : undefined}
        aria-invalid={error ? 'true' : undefined}
        aria-describedby={error || hint ? `${uid}-msg` : undefined}
        {disabled}
        value={text}
        onfocus={(e) => e.currentTarget.select()}
        onclick={show}
        oninput={(e) => {
          query = e.currentTarget.value;
          open = true;
          active = 0;
        }}
        onblur={close}
        {onkeydown}
      />
      <Icon name="chevron-down" class="chevron" />
    </div>
    <ul id="{uid}-list" role="listbox" aria-label={label} class="list" hidden={!open} bind:this={list}>
      {#each results as z, i (z.name)}
        <!-- Keys are handled on the combobox (aria-activedescendant). -->
        <!-- svelte-ignore a11y_click_events_have_key_events -->
        <li
          id="{uid}-o{i}"
          role="option"
          aria-selected={z.name === value}
          class={[i === active && 'active']}
          onmousedown={(e) => e.preventDefault()}
          onclick={() => pick(z)}
          onmousemove={() => (active = i)}
        >
          <span>{zoneLabel(z.name)}</span>
          {#if z.name === value}<Icon name="check" size={16} />{/if}
        </li>
      {:else}
        <li class="empty">{t('setup.system.zone.none')}</li>
      {/each}
    </ul>
  </div>
  {#if error}
    <span id="{uid}-msg" class="error">{error}</span>
  {:else if hint}
    <span id="{uid}-msg" class="hint">{hint}</span>
  {/if}
</div>

<style>
  .anchor {
    position: relative;
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 6px;
    min-width: 0;
  }
  .label {
    font-size: 13px;
    font-weight: 500;
    line-height: 18px;
  }
  .hint,
  .error {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .error {
    color: var(--danger);
    font-weight: 500;
  }
  .input {
    display: flex;
    align-items: center;
    gap: var(--space-2);
    height: var(--control-md);
    padding: 0 12px;
    background: var(--surface);
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    color: var(--ink-muted);
  }
  .input:focus-within {
    border-color: var(--accent);
    box-shadow: 0 0 0 1px var(--accent);
  }
  .invalid,
  .invalid:focus-within {
    border-color: var(--danger);
    box-shadow: 0 0 0 1px var(--danger);
  }
  input {
    flex: 1;
    min-width: 0;
    height: 100%;
    border: 0;
    padding: 0;
    background: transparent;
    font: inherit;
    font-size: 14px;
    color: var(--ink);
    outline: none;
  }
  .input:has(input:disabled) {
    opacity: 0.5;
  }
  .list {
    position: absolute;
    z-index: 5;
    top: calc(100% + 4px);
    left: 0;
    right: 0;
    max-height: 280px;
    overflow-y: auto;
    margin: 0;
    padding: 4px;
    list-style: none;
    background: var(--surface);
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    box-shadow: var(--shadow-2, var(--shadow-1));
  }
  .list[hidden] {
    display: none;
  }
  li {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    min-height: 36px;
    padding: 0 10px;
    border-radius: var(--radius-sm);
    font-size: 14px;
    color: var(--ink);
    cursor: pointer;
  }
  li.active {
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  li[aria-selected='true'] {
    font-weight: 600;
  }
  li.empty {
    color: var(--ink-muted);
    cursor: default;
  }
  @media (pointer: coarse) {
    .input {
      height: var(--control-lg);
    }
    input {
      font-size: 16px;
    }
    li {
      min-height: 44px;
    }
  }
</style>
