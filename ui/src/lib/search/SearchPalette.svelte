<!--
  @component
  The global search and command palette (board Search; design system SearchPalette). Lazy-loaded by
  SearchHost the first time search opens, then stays mounted and shows itself while `search.open` is set.
  - Results grouped as Actions, Settings, Clients, Wi-Fi networks, Firewall rules; matches highlighted.
  - Keyboard: ↑ ↓ Home End move, Enter opens, Esc closes, Tab stays inside. The input is an ARIA combobox.
  - Empty query: recent searches and the actions. No match: an empty state with examples.
  - Actions with `confirm` (anything that changes the router) open a confirm dialog; they never run directly.
  - Below 640 px it is a full-screen sheet with a Cancel button.
-->
<script module lang="ts">
  import { core } from './content';
  import { register, type SearchModule } from './registry';

  // The built-in entries and every screen's `src/routes/<id>/search.ts`, bundled with the palette.
  register(core);
  for (const mod of Object.values(
    import.meta.glob<SearchModule>('../../routes/*/search.ts', { eager: true }),
  ))
    register(mod);
</script>

<script lang="ts">
  import { untrack } from 'svelte';
  import { MediaQuery } from 'svelte/reactivity';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import { navigate } from '$lib/router.svelte';
  import { search } from '$lib/shell/state.svelte';
  import { switchMode } from '$lib/switch-mode.svelte';
  import { toast } from '$lib/toast.svelte';
  import Button from '$lib/components/Button.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { settingPath } from './focus';
  import { parseSynonyms, segments, type Ranges } from './rank';
  import { addRecent, clearRecent, readRecent } from './recent';
  import { loadDynamic, search as find, staticEntries, type SearchEntry } from './registry';

  type Option = { kind: 'entry'; entry: SearchEntry; ranges: Ranges } | { kind: 'recent'; text: string };
  interface Section {
    key: string;
    label: string;
    start: number;
    options: Option[];
  }

  const uid = $props.id();
  const phone = new MediaQuery('max-width: 639.98px');

  let dialog: HTMLDialogElement | undefined = $state();
  let input: HTMLInputElement | undefined = $state();
  let query = $state('');
  let active = $state(0);
  let entries: SearchEntry[] = $state.raw([]);
  let loading = $state(false);
  let recent = $state(readRecent());
  let synonyms = parseSynonyms(t('search.synonyms'));
  let trigger: HTMLElement | null = null;
  let generation = 0;

  let confirming: SearchEntry | null = $state(null);
  let busy = $state(false);

  const sections: Section[] = $derived.by(() => {
    const out: Section[] = [];
    let start = 0;
    const add = (key: string, label: string, options: Option[]) => {
      if (options.length === 0) return;
      out.push({ key, label, start, options });
      start += options.length;
    };
    if (query.trim()) {
      for (const g of find(entries, query, { synonyms })) {
        add(
          g.group,
          t(`search.group.${g.group}`),
          g.hits.map((h) => ({ kind: 'entry', entry: h.entry, ranges: h.ranges })),
        );
      }
    } else {
      add(
        'recent',
        t('search.group.recent'),
        recent.map((text) => ({ kind: 'recent', text })),
      );
      add(
        'actions',
        t('search.group.actions'),
        entries.filter((e) => e.group === 'actions').map((entry) => ({ kind: 'entry', entry, ranges: [] })),
      );
    }
    return out;
  });
  const options = $derived(sections.flatMap((s) => s.options));
  const current = $derived(Math.max(0, Math.min(active, options.length - 1)));
  const optId = (i: number) => `${uid}-opt-${i}`;
  const key = (o: Option | undefined) => (o?.kind === 'entry' ? o.entry.id : o && `recent:${o.text}`);

  // Follow `search.open` (set by the shell, the shortcut, and close()).
  $effect(() => {
    if (search.open) untrack(show);
    else untrack(() => hide(true));
  });

  // Keep the active option visible.
  $effect(() => {
    if (!search.open || options.length === 0) return;
    document.getElementById(optId(current))?.scrollIntoView?.({ block: 'nearest' });
  });

  function show() {
    if (!dialog || dialog.hasAttribute('open')) return;
    trigger = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    query = search.query;
    active = 0;
    recent = readRecent();
    synonyms = parseSynonyms(t('search.synonyms'));
    // switch mode (#401): what a switch does not have is not found; the way out of the mode is.
    const shown = (e: SearchEntry) =>
      e.id === 'setting.internet.mode' || !switchMode.hides(e.route?.split(/[/?]/)[1] ?? '');
    entries = staticEntries().filter(shown);
    const gen = ++generation;
    loading = true;
    void loadDynamic((more) => {
      if (gen !== generation) return;
      const ids = new Set(entries.map((e) => e.id));
      // Late results must not move the highlight away from the option the user picked.
      const was = active > 0 ? key(options[current]) : undefined;
      entries = [...entries, ...more.filter((e) => !ids.has(e.id) && shown(e))];
      if (was)
        active = Math.max(
          0,
          options.findIndex((o) => key(o) === was),
        );
    }).finally(() => {
      if (gen === generation) loading = false;
    });
    if (typeof dialog.showModal === 'function') dialog.showModal();
    else dialog.setAttribute('open', '');
    input?.focus();
    input?.setSelectionRange(query.length, query.length);
  }

  function hide(restoreFocus: boolean) {
    if (!dialog?.hasAttribute('open')) return;
    generation++;
    if (typeof dialog.close === 'function') dialog.close();
    else dialog.removeAttribute('open');
    if (restoreFocus && trigger?.isConnected) trigger.focus();
  }

  function close() {
    hide(true);
    search.open = false;
  }

  async function run(entry: SearchEntry) {
    const action = entry.action!;
    try {
      await action.run();
      if (action.done) toast({ title: action.done });
    } catch {
      toast({ title: t('search.action.failed', { action: entry.title }), tone: 'danger' });
    }
  }

  function choose(option: Option | undefined) {
    if (!option) return;
    if (option.kind === 'recent') {
      query = option.text;
      active = 0;
      input?.focus();
      return;
    }
    const { entry } = option;
    if (query.trim()) recent = addRecent(query);
    close();
    if (entry.action?.confirm) {
      confirming = entry;
    } else if (entry.action) {
      void run(entry);
    } else if (entry.route) {
      navigate(settingPath(entry.route, entry.field));
    }
  }

  async function confirm() {
    if (!confirming) return;
    busy = true;
    await run(confirming);
    busy = false;
    confirming = null;
  }

  function move(to: number) {
    const n = options.length;
    if (n === 0) return;
    active = ((to % n) + n) % n;
  }

  const FOCUSABLE = 'input, button:not([disabled]), [href]';

  function onkeydown(e: KeyboardEvent) {
    const plain = !e.shiftKey && !e.altKey && !e.ctrlKey && !e.metaKey;
    switch (e.key) {
      case 'ArrowDown':
        e.preventDefault();
        move(current + 1);
        break;
      case 'ArrowUp':
        e.preventDefault();
        move(current - 1);
        break;
      case 'Home':
      case 'End':
        if (!plain || options.length === 0) return;
        e.preventDefault();
        move(e.key === 'Home' ? 0 : options.length - 1);
        break;
      case 'Enter':
        if (e.target !== input) return;
        e.preventDefault();
        choose(options[current]);
        break;
      case 'Escape':
        e.preventDefault();
        e.stopPropagation();
        close();
        break;
      case 'Tab': {
        const items = [...(dialog?.querySelectorAll<HTMLElement>(FOCUSABLE) ?? [])];
        if (items.length === 0) return;
        const first = items[0]!;
        const last = items[items.length - 1]!;
        if (e.shiftKey && document.activeElement === first) {
          e.preventDefault();
          last.focus();
        } else if (!e.shiftKey && document.activeElement === last) {
          e.preventDefault();
          first.focus();
        }
        break;
      }
    }
  }

  function title(entry: SearchEntry): string {
    return entry.title;
  }
  function icon(entry: SearchEntry): IconName {
    return entry.icon ?? 'chevron-right';
  }
  function hint(entry: SearchEntry): string | undefined {
    return entry.hint ?? (entry.action?.confirm ? t('search.hint.asksFirst') : undefined);
  }
</script>

<dialog
  bind:this={dialog}
  class="palette"
  aria-label={t('search.dialog')}
  {onkeydown}
  oncancel={(e) => {
    e.preventDefault();
    close();
  }}
  onclick={(e) => e.target === dialog && close()}
>
  <div class="panel">
    <div class="input-row">
      <Icon name="search" size={18} />
      <input
        bind:this={input}
        bind:value={query}
        oninput={() => (active = 0)}
        type="text"
        role="combobox"
        aria-label={t('search.label')}
        aria-expanded={options.length > 0}
        aria-controls="{uid}-list"
        aria-autocomplete="list"
        aria-activedescendant={options.length > 0 ? optId(current) : undefined}
        placeholder={t('search.placeholder')}
        autocomplete="off"
        autocapitalize="off"
        spellcheck="false"
        enterkeyhint="go"
      />
      {#if phone.current}
        <button type="button" class="cancel" onclick={close}>{t('common.cancel')}</button>
      {:else}
        <kbd aria-hidden="true">Esc</kbd>
      {/if}
    </div>

    <div class="results">
      {#if options.length > 0}
        <div id="{uid}-list" role="listbox" aria-label={t('search.results')}>
          {#each sections as s (s.key)}
            <div role="group" aria-labelledby="{uid}-g-{s.key}">
              <div id="{uid}-g-{s.key}" class="group-label">{s.label}</div>
              {#each s.options as o, k (key(o))}
                {const i = $derived(s.start + k)}
                <!-- Options are chosen with the keyboard through the combobox; the click is for pointers. -->
                <!-- svelte-ignore a11y_click_events_have_key_events -->
                <div
                  id={optId(i)}
                  role="option"
                  aria-selected={i === current}
                  tabindex="-1"
                  class={['option', i === current && 'active']}
                  onclick={() => choose(o)}
                  onpointermove={() => (active = i)}
                >
                  {#if o.kind === 'recent'}
                    <span class="ico"><Icon name="search" size={18} /></span>
                    <span class="text"><span class="title">{o.text}</span></span>
                  {:else}
                    <span class={['ico', o.entry.danger && 'danger']}>
                      <Icon name={icon(o.entry)} size={18} />
                    </span>
                    <span class="text">
                      <span class="title">
                        {#each segments(title(o.entry), o.ranges) as part, n (n)}{#if part.mark}<mark>
                              {part.text}
                            </mark>{:else}{part.text}{/if}{/each}
                      </span>
                      {#if o.entry.subtitle}<span class="sub">{o.entry.subtitle}</span>{/if}
                    </span>
                    {#if hint(o.entry)}<span class="hint">{hint(o.entry)}</span>{/if}
                  {/if}
                  {#if i === current && !phone.current}<kbd aria-hidden="true">↵</kbd>{/if}
                </div>
              {/each}
            </div>
          {/each}
        </div>
      {:else if loading}
        <p class="searching">{t('search.searching')}</p>
      {:else}
        <EmptyState
          icon="search"
          title={t('search.empty.title', { query: query.trim() })}
          body={t('search.empty.body')}
        />
      {/if}
    </div>

    <p class="sr-only" aria-live="polite">
      {query.trim() && !loading
        ? options.length === 1
          ? t('search.count.one')
          : t('search.count', { count: options.length })
        : ''}
    </p>

    {#if !query.trim() && recent.length > 0}
      <div class="recent-bar">
        <button
          type="button"
          class="link"
          onclick={() => {
            clearRecent();
            recent = [];
            input?.focus();
          }}
        >
          {t('search.recent.clear')}
        </button>
      </div>
    {/if}

    {#if !phone.current}
      <div class="foot" aria-hidden="true">
        <span><kbd>↑</kbd> <kbd>↓</kbd> {t('search.foot.move')}</span>
        <span><kbd>↵</kbd> {t('search.foot.open')}</span>
        <span><kbd>Esc</kbd> {t('search.foot.close')}</span>
      </div>
    {/if}
  </div>
</dialog>

<Modal
  open={confirming !== null}
  title={confirming?.action?.confirm?.title ?? ''}
  description={confirming?.action?.confirm?.body}
  icon={confirming?.icon}
  tone={confirming?.danger ? 'danger' : undefined}
  {busy}
  onClose={() => (confirming = null)}
>
  {#snippet footer()}
    <Button onclick={() => (confirming = null)} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant={confirming?.danger ? 'danger' : 'primary'} onclick={confirm} disabled={busy}>
      {confirming?.action?.confirm?.label}
    </Button>
  {/snippet}
</Modal>

<style>
  .palette {
    margin: 96px auto auto;
    padding: 0;
    border: 0;
    width: min(640px, calc(100vw - 32px));
    max-width: none;
    max-height: calc(100dvh - 128px);
    background: transparent;
    color: var(--ink);
    overflow: visible;
  }
  .palette::backdrop {
    background: var(--scrim);
  }
  .panel {
    display: flex;
    flex-direction: column;
    max-height: calc(100dvh - 128px);
    background: var(--surface-raised);
    border-radius: var(--radius-xl);
    box-shadow: var(--shadow-overlay);
    overflow: hidden;
    font-size: 14px;
    line-height: 20px;
  }
  .input-row {
    flex-shrink: 0;
    display: flex;
    align-items: center;
    gap: 10px;
    height: 56px;
    padding: 0 18px;
    border-bottom: 1px solid var(--border);
    color: var(--ink-muted);
  }
  input {
    flex: 1;
    min-width: 0;
    height: 100%;
    padding: 0;
    border: 0;
    background: transparent;
    font: inherit;
    font-size: 16px;
    color: var(--ink);
    outline: none;
  }
  input::placeholder {
    color: var(--ink-muted);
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
  .results {
    flex: 1;
    min-height: 0;
    max-height: 420px;
    overflow-y: auto;
    padding: 8px;
  }
  .group-label {
    padding: 10px 10px 4px;
    font-size: 11px;
    font-weight: 600;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    color: var(--ink-muted);
  }
  .option {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 44px;
    margin-top: 2px;
    padding: 6px 10px;
    border-radius: var(--radius-md);
    cursor: pointer;
    outline: none;
  }
  .option.active {
    background: var(--accent-tint);
  }
  .option.active .title {
    color: var(--accent-ink);
  }
  .ico {
    width: 30px;
    height: 30px;
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    border-radius: 8px;
    background: var(--surface-sunken);
    color: var(--ink-muted);
  }
  .ico.danger {
    background: var(--danger-tint);
    color: var(--danger);
  }
  .text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .title {
    font-weight: 500;
    overflow-wrap: anywhere;
  }
  mark {
    background: transparent;
    color: inherit;
    font-weight: 700;
    text-decoration: underline;
    text-underline-offset: 2px;
  }
  .sub {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .hint {
    flex-shrink: 0;
    font-size: 12px;
    color: var(--ink-muted);
  }
  .searching {
    margin: 0;
    padding: 24px 10px;
    text-align: center;
    color: var(--ink-muted);
  }
  .recent-bar {
    flex-shrink: 0;
    display: flex;
    justify-content: flex-end;
    padding: 0 8px 4px;
  }
  .link,
  .cancel {
    min-height: 32px;
    padding: 0 10px;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    font: inherit;
    font-weight: 500;
    color: var(--accent-ink);
    cursor: pointer;
  }
  .link:hover,
  .cancel:hover {
    background: var(--surface-sunken);
  }
  .foot {
    flex-shrink: 0;
    display: flex;
    flex-wrap: wrap;
    gap: 16px;
    padding: 10px 18px;
    border-top: 1px solid var(--border);
    font-size: 12px;
    color: var(--ink-muted);
  }
  @media (pointer: coarse) {
    .link,
    .cancel {
      min-height: var(--touch-target);
    }
  }
  /* Phones: a full-screen sheet. */
  @media (max-width: 639.98px) {
    .palette {
      margin: 0;
      width: 100%;
      height: 100dvh;
      max-height: none;
    }
    .panel {
      height: 100%;
      max-height: none;
      border-radius: 0;
      box-shadow: none;
    }
    .input-row {
      gap: 8px;
      padding: 0 4px 0 16px;
    }
    .cancel {
      min-height: var(--touch-target);
    }
    .results {
      max-height: none;
    }
    .option {
      min-height: 52px;
    }
  }
</style>
