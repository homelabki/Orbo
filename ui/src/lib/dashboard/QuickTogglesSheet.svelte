<!--
  @component
  The dashboard's "Customize" side sheet (#287, direction B): numbered slots "On the dashboard" (up to
  eight, #307), each dragged by its handle to a new place (pointer events: mouse, pen and touch; a dashed
  placeholder shows where it lands) or moved with the arrow keys on the focused handle (announced), or
  removed, and the "Available" toggles below. When the slots are full, "Add" becomes "Swap in…" and asks
  which slot to replace. Every change is
  saved on the router right away (`orbo.main.quick`, #204), so the tiles behind the sheet follow live.
  The dashboard is the only place to choose them (no longer in Settings).
-->
<script lang="ts">
  import { tick } from 'svelte';
  import { t } from '$i18n';
  import { readOnly } from '$lib/access.svelte'; // accounts (#257)
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import type { IconName } from '$lib/icons';
  import { describeError } from '$lib/states/describe';
  import { toast } from '$lib/toast.svelte';
  import { DEFAULT_QUICK, MAX_QUICK, quick, type QuickId } from './quick.svelte';

  export interface QuickLook {
    title: string;
    subtitle: string;
    icon: IconName;
    tone: 'info' | 'success' | 'warning' | 'iot';
  }

  interface Props {
    open?: boolean;
    /** Parental groups: `pause:*` (the default) is the first one. */
    groups: { id: string }[];
    /** Every toggle that can be chosen, in the order "Available" lists them (#307). */
    options: QuickId[];
    /** How a toggle looks on the dashboard (null: it no longer exists). */
    look: (id: QuickId) => QuickLook | null;
  }

  let { open = $bindable(false), groups, options, look }: Props = $props();

  /** `pause:*` (the default) means the first group. */
  const norm = (id: QuickId): QuickId => (id === 'pause:*' && groups[0] ? `pause:${groups[0].id}` : id);
  const withLook = (id: QuickId) => ({ id, look: look(id) });
  const slots = $derived(
    quick.ids
      .map(norm)
      .map(withLook)
      .filter((x): x is { id: QuickId; look: QuickLook } => !!x.look),
  );
  const chosen = $derived(slots.map((x) => x.id));
  const avail = $derived(
    options
      .filter((id) => !chosen.includes(id))
      .map(withLook)
      .filter((x): x is { id: QuickId; look: QuickLook } => !!x.look),
  );
  const full = $derived(chosen.length >= MAX_QUICK);

  /** The available toggle waiting for the slot it replaces. */
  let swapping = $state<{ id: QuickId; title: string } | null>(null);
  /** Saves still on their way to the router. */
  let saving = $state(0);
  /** The choice cannot change now; arrow-key moves only wait for the list to be read (they queue up). */
  const frozen = $derived(!quick.loaded || readOnly());
  const locked = $derived(frozen || saving > 0);
  let root = $state<HTMLElement>();

  $effect(() => {
    if (!open) {
      swapping = null;
      drag = null;
    }
  });

  /** Save, then put the keyboard focus back on `focus` (a selector inside the sheet), or the first that exists. */
  async function save(ids: QuickId[], ...focus: string[]) {
    saving++;
    const r = await quick.set(ids);
    saving--;
    if (!r.ok) {
      const d = describeError(r.error);
      toast({ tone: 'danger', title: t('dashboard.quick.saveFailed'), body: `${d.reason} ${d.fix}` });
    }
    await tick();
    for (const sel of [...focus, '[data-focus-home]']) {
      const el = root?.querySelector<HTMLElement>(sel);
      if (el && !(el as HTMLButtonElement).disabled) {
        el.focus();
        break;
      }
    }
  }

  const at = (id: QuickId, action: string) => `[data-id="${id}"] [data-action="${action}"]`;

  /** Read by screen readers after a move (aria-live). */
  let said = $state('');

  /** `id` to position `to` (0-based): saved, focus back on its handle, announced. */
  function moveTo(id: QuickId, to: number) {
    const ids = chosen.filter((x) => x !== id);
    ids.splice(to, 0, id);
    if (ids.every((x, k) => x === chosen[k])) return;
    const name = slots.find((x) => x.id === id)?.look.title ?? '';
    said = t('dashboard.quick.moved', { name, n: to + 1, count: ids.length });
    void save(ids, at(id, 'drag'));
  }

  /** Arrow keys (and Home/End) on a handle move its toggle. */
  function onKey(e: KeyboardEvent, id: QuickId) {
    if (frozen || drag) return;
    const i = chosen.indexOf(id);
    const to =
      e.key === 'ArrowUp' || e.key === 'ArrowLeft'
        ? i - 1
        : e.key === 'ArrowDown' || e.key === 'ArrowRight'
          ? i + 1
          : e.key === 'Home'
            ? 0
            : e.key === 'End'
              ? chosen.length - 1
              : null;
    if (to === null) return;
    e.preventDefault();
    if (to >= 0 && to < chosen.length) moveTo(id, to);
  }

  // drag and drop (#307): pointer events, so mouse, pen and touch work alike, without a library.
  interface Drag {
    id: QuickId;
    pointer: number;
    /** Where it lands (index among the slots), shown by the placeholder. */
    to: number;
    /** The ghost's top, relative to the list. */
    top: number;
    /** Pointer to the slot's top edge when it was picked up. */
    grab: number;
    height: number;
  }
  let drag = $state<Drag | null>(null);
  let list = $state<HTMLElement>();

  function onDown(e: PointerEvent, id: QuickId) {
    if (frozen || drag || swapping || !e.isPrimary || (e.pointerType === 'mouse' && e.button !== 0)) return;
    const li = (e.currentTarget as HTMLElement).closest('li')!;
    const box = li.getBoundingClientRect();
    const top = box.top - list!.getBoundingClientRect().top;
    e.preventDefault();
    (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
    drag = {
      id,
      pointer: e.pointerId,
      to: chosen.indexOf(id),
      top,
      grab: e.clientY - box.top,
      height: box.height,
    };
  }

  function onMove(e: PointerEvent) {
    if (!drag || e.pointerId !== drag.pointer || !list) return;
    const base = list.getBoundingClientRect().top;
    const top = e.clientY - drag.grab - base;
    // The other slots' middles (placeholder left out): the ghost's middle lands after those above it.
    const mid = top + drag.height / 2;
    const others = [...list.querySelectorAll<HTMLElement>('li[data-id]')].filter(
      (el) => el.dataset.id !== drag!.id,
    );
    const to = others.filter((el) => {
      const r = el.getBoundingClientRect();
      return r.top - base + r.height / 2 < mid;
    }).length;
    drag = { ...drag, top, to };
  }

  function onUp(e: PointerEvent) {
    if (!drag || e.pointerId !== drag.pointer) return;
    const { id, to } = drag;
    drag = null;
    moveTo(id, to);
  }

  function cancelDrag(e: PointerEvent) {
    if (!drag || e.pointerId !== drag.pointer) return;
    const id = drag.id;
    drag = null;
    void tick().then(() => root?.querySelector<HTMLElement>(at(id, 'drag'))?.focus());
  }

  /** The slots in the order shown: while dragging, the dragged one sits where it would land. */
  const shown = $derived.by(() => {
    if (!drag) return slots;
    const d = slots.find((x) => x.id === drag!.id);
    if (!d) return slots;
    const rest = slots.filter((x) => x.id !== drag!.id);
    rest.splice(drag.to, 0, d);
    return rest;
  });
  const ghost = $derived(drag ? slots.find((x) => x.id === drag!.id) : undefined);

  function remove(i: number) {
    const next = chosen[i + 1] ?? chosen[i - 1];
    void save(
      chosen.filter((_, j) => j !== i),
      ...(next ? [at(next, 'remove')] : []),
      '[data-action="add"]',
    );
  }

  const add = (id: QuickId) => void save([...chosen, id], at(id, 'remove'));

  async function startSwap(id: QuickId, title: string) {
    swapping = { id, title };
    await tick();
    root?.querySelector<HTMLElement>('[data-action="replace"]')?.focus();
  }

  function replace(old: QuickId) {
    const id = swapping!.id;
    swapping = null;
    void save(
      chosen.map((x) => (x === old ? id : x)),
      at(id, 'remove'),
    );
  }

  async function cancelSwap() {
    const id = swapping?.id;
    swapping = null;
    await tick();
    if (id) root?.querySelector<HTMLElement>(`[data-id="${id}"] button`)?.focus();
  }
</script>

{#snippet icon(l: QuickLook)}
  <span class={['ico', l.tone]}><Icon name={l.icon} size={16} strokeWidth={2} /></span>
{/snippet}

<svelte:window onpointermove={onMove} onpointerup={onUp} onpointercancel={cancelDrag} />

<Modal bind:open title={t('dashboard.quick.customizeTitle')} sheet onClose={() => (open = false)}>
  <div class="body" bind:this={root}>
    <div class="h">
      <h3 tabindex="-1" data-focus-home>{t('dashboard.quick.onDashboard')}</h3>
      <span class="muted">{t('dashboard.quick.slots', { n: chosen.length, max: MAX_QUICK })}</span>
    </div>
    {#if swapping}
      <p class="hint" role="status">{t('dashboard.quick.swapHint', { name: swapping.title })}</p>
    {/if}
    <p id="quick-drag-hint" class="muted note">{t('dashboard.quick.dragHint')}</p>
    <span class="sr-only" aria-live="polite" aria-atomic="true">{said}</span>
    <ol class={['list', 'slots', { dragging: !!drag }]} bind:this={list}>
      {#each shown as s, i (s.id)}
        <li class={['slot', { placeholder: drag?.id === s.id }]} data-id={s.id}>
          {#if swapping}
            <span class="pos" aria-hidden="true">{i + 1}</span>
          {:else}
            <button
              type="button"
              class="handle"
              data-action="drag"
              aria-label={t('dashboard.quick.dragAria', {
                name: s.look.title,
                n: i + 1,
                count: shown.length,
              })}
              aria-describedby="quick-drag-hint"
              aria-disabled={frozen}
              onpointerdown={(e) => onDown(e, s.id)}
              onkeydown={(e) => onKey(e, s.id)}
            >
              <span class="pos" aria-hidden="true">{i + 1}</span>
              <Icon name="grip" size={16} strokeWidth={3} />
            </button>
          {/if}
          {@render icon(s.look)}
          <span class="name">{s.look.title}</span>
          {#if swapping}
            <Button
              size="sm"
              variant="primary"
              data-action="replace"
              aria-label={t('dashboard.quick.replaceAria', { name: s.look.title, with: swapping.title })}
              disabled={locked}
              onclick={() => replace(s.id)}
            >
              {t('dashboard.quick.replace')}
            </Button>
          {:else}
            <Button
              size="sm"
              variant="ghost"
              iconOnly
              icon="close"
              data-action="remove"
              disabled={locked}
              onclick={() => remove(i)}
            >
              {t('dashboard.quick.remove', { name: s.look.title })}
            </Button>
          {/if}
        </li>
      {/each}
      {#if slots.length < MAX_QUICK}
        <li class="slot empty">
          <span class="pos" aria-hidden="true">{slots.length + 1}</span>
          {t('dashboard.quick.empty')}
        </li>
      {/if}
      {#if drag && ghost}
        <li class="slot ghost" aria-hidden="true" style:top="{drag.top}px" style:height="{drag.height}px">
          <span class="handle"><Icon name="grip" size={16} strokeWidth={3} /></span>
          {@render icon(ghost.look)}
          <span class="name">{ghost.look.title}</span>
        </li>
      {/if}
    </ol>
    {#if swapping}
      <div><Button size="sm" onclick={cancelSwap}>{t('common.cancel')}</Button></div>
    {/if}

    <h3 class="avail">{t('dashboard.quick.available')}</h3>
    {#if avail.length}
      <ul class="list">
        {#each avail as o (o.id)}
          <li class="opt" data-id={o.id}>
            {@render icon(o.look)}
            <span class="name">
              <strong>{o.look.title}</strong>
              <span class="muted">{o.look.subtitle}</span>
            </span>
            {#if full}
              <Button
                size="sm"
                data-action="swap"
                aria-label={t('dashboard.quick.swapAria', { name: o.look.title })}
                disabled={locked || !!swapping}
                onclick={() => startSwap(o.id, o.look.title)}
              >
                {t('dashboard.quick.swap')}
              </Button>
            {:else}
              <Button
                size="sm"
                icon="plus"
                data-action="add"
                aria-label={t('dashboard.quick.addAria', { name: o.look.title })}
                disabled={locked}
                onclick={() => add(o.id)}
              >
                {t('dashboard.quick.add')}
              </Button>
            {/if}
          </li>
        {/each}
      </ul>
    {:else}
      <p class="muted">{t('dashboard.quick.allShown')}</p>
    {/if}
  </div>

  {#snippet footer()}
    <Button
      size="sm"
      variant="ghost"
      class="quick-reset"
      disabled={locked}
      onclick={() => save([...DEFAULT_QUICK])}
    >
      {t('dashboard.quick.reset')}
    </Button>
    <Button variant="primary" readonlyOk onclick={() => (open = false)}>{t('dashboard.quick.done')}</Button>
  {/snippet}
</Modal>

<style>
  .body {
    flex: 1;
    min-height: 0;
    overflow-y: auto;
    display: flex;
    flex-direction: column;
    gap: var(--space-2);
    margin: 0 calc(-1 * var(--space-2));
    padding: 0 var(--space-2);
  }
  .h {
    display: flex;
    align-items: baseline;
    gap: var(--space-2);
  }
  .h h3 {
    flex: 1;
  }
  h3 {
    margin: 0;
    font-size: 14px;
    font-weight: 600;
  }
  h3:focus {
    outline: none;
  }
  .avail {
    margin-top: var(--space-4);
  }
  .muted {
    font-size: 13px;
    color: var(--ink-muted);
  }
  .note {
    margin: 0;
  }
  .hint {
    margin: 0;
    font-size: 13px;
    color: var(--accent-ink);
  }
  .list {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .slot,
  .opt {
    display: flex;
    align-items: center;
    gap: var(--space-2);
    min-height: 46px;
    padding: 6px 6px 6px 10px;
    border-radius: var(--radius-lg);
  }
  .slot {
    border: 1px solid var(--border);
    background: var(--surface);
  }
  /* drag and drop (#307) */
  .slots {
    position: relative;
  }
  .dragging {
    user-select: none;
    -webkit-user-select: none;
  }
  .handle {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    margin: -6px 0 -6px -6px;
    padding: 6px 4px 6px 6px;
    min-height: 44px;
    border: none;
    border-radius: var(--radius-md);
    background: none;
    color: var(--ink-muted);
    cursor: grab;
    touch-action: none;
  }
  .handle:hover {
    background: var(--surface-sunken);
  }
  .handle[aria-disabled='true'] {
    cursor: default;
  }
  .dragging,
  .dragging .handle {
    cursor: grabbing;
  }
  .slot.placeholder {
    border: 2px dashed var(--accent);
    background: var(--accent-tint);
  }
  .slot.placeholder > :global(*) {
    visibility: hidden;
  }
  .slot.ghost {
    position: absolute;
    left: 0;
    right: 0;
    z-index: 1;
    pointer-events: none;
    box-shadow: var(--shadow-overlay);
    border-color: var(--accent);
  }
  .slot.empty {
    border: 2px dashed var(--border-strong);
    background: none;
    color: var(--ink-muted);
    font-size: 13px;
  }
  .opt {
    background: var(--surface-sunken);
  }
  .pos {
    width: 22px;
    height: 22px;
    flex-shrink: 0;
    border-radius: var(--radius-pill);
    background: var(--accent-tint);
    color: var(--accent-ink);
    font-size: 12px;
    font-weight: 700;
    display: inline-flex;
    align-items: center;
    justify-content: center;
  }
  .empty .pos {
    background: none;
    border: 1px solid var(--border-strong);
    color: var(--ink-muted);
  }
  .ico {
    width: 32px;
    height: 32px;
    flex-shrink: 0;
    border-radius: 10px;
    display: flex;
    align-items: center;
    justify-content: center;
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
  .iot {
    background: var(--surface-sunken);
    color: var(--role-iot);
  }
  .opt .iot {
    background: var(--surface);
  }
  .name {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    font-weight: 600;
  }
  .name .muted {
    font-size: 12px;
    font-weight: 400;
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip: rect(0 0 0 0);
    white-space: nowrap;
  }
  :global(.quick-reset) {
    margin-right: auto;
  }
</style>
