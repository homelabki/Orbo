<!--
  @component
  A dialog that asks one question before an important action (reboot, factory reset, block a device).
  While open it is moved to <body>, everything else is made `inert`, page scroll is locked and Tab stays inside.
  Focus moves to the first control on open and returns to the trigger on close. Esc and the close button call
  `onClose` (default: set `open` to false) unless `busy` is set; `onClose={null}` hides the close button and
  makes the dialog non-dismissible. The confirm button repeats the action ("Reboot now"); primary goes last.
  `sheet` slides it in at the right edge, full height, over a lighter scrim so the page behind stays readable
  (a full screen on a phone); its content should scroll on its own (`flex: 1; overflow: auto`).
-->
<script lang="ts">
  import { fromAction } from 'svelte/attachments';
  import type { Snippet } from 'svelte';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Button from './Button.svelte';
  import Icon from './Icon.svelte';

  interface Props {
    open?: boolean;
    title: string;
    description?: string;
    icon?: IconName;
    tone?: 'danger';
    /** Called by Esc and the close button. `null` makes the dialog non-dismissible. */
    onClose?: (() => void) | null;
    /** An action is in progress: Esc and close do nothing. */
    busy?: boolean;
    width?: number;
    /** A side sheet at the right edge instead of a centred dialog. */
    sheet?: boolean;
    footer?: Snippet;
    class?: string;
    children?: Snippet;
  }

  let {
    open = $bindable(false),
    title,
    description,
    icon,
    tone,
    onClose,
    busy = false,
    width,
    sheet = false,
    footer,
    class: cls,
    children,
  }: Props = $props();

  const uid = $props.id();
  const dismissible = $derived(onClose !== null);

  function close() {
    if (!dismissible || busy) return;
    if (onClose) onClose();
    else open = false;
  }

  const FOCUSABLE =
    'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

  function focusables(root: HTMLElement): HTMLElement[] {
    return [...root.querySelectorAll<HTMLElement>(FOCUSABLE)].filter((el) => !el.hidden);
  }

  /** Portal to <body>, make the rest of the page inert, lock scroll, manage focus. */
  function layer(node: HTMLElement) {
    const trigger = document.activeElement as HTMLElement | null;
    document.body.appendChild(node);
    const made: Element[] = [];
    for (const el of document.body.children) {
      if (el !== node && !el.hasAttribute('inert')) {
        el.setAttribute('inert', '');
        made.push(el);
      }
    }
    const overflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    const panel = node.querySelector<HTMLElement>('[role="dialog"]')!;
    (focusables(panel)[0] ?? panel).focus();

    return {
      destroy() {
        for (const el of made) el.removeAttribute('inert');
        document.body.style.overflow = overflow;
        node.remove();
        if (trigger?.isConnected) trigger.focus();
      },
    };
  }

  function onkeydown(e: KeyboardEvent) {
    if (e.key === 'Escape') {
      e.stopPropagation();
      e.preventDefault();
      close();
    } else if (e.key === 'Tab') {
      const items = focusables(e.currentTarget as HTMLElement);
      if (items.length === 0) {
        e.preventDefault();
        return;
      }
      const first = items[0]!;
      const last = items[items.length - 1]!;
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    }
  }
</script>

{#if open}
  <div class={['scrim', sheet && 'sheet']} {@attach fromAction(layer)}>
    <div
      class={['modal', sheet && 'sheet', cls]}
      role="dialog"
      aria-modal="true"
      aria-labelledby="{uid}-title"
      aria-describedby={description ? `${uid}-desc` : undefined}
      aria-busy={busy || undefined}
      tabindex="-1"
      style:max-width={width ? `${width}px` : undefined}
      {onkeydown}
    >
      <div class="head">
        {#if icon}<span class={['ico', tone]}><Icon name={icon} size={22} /></span>{/if}
        <div class="heading">
          <h2 id="{uid}-title" class="title">{title}</h2>
          {#if description}<p id="{uid}-desc" class="desc">{description}</p>{/if}
        </div>
        {#if dismissible}
          <Button variant="ghost" size="sm" iconOnly icon="close" onclick={close} disabled={busy}>
            {t('common.close')}
          </Button>
        {/if}
      </div>
      {@render children?.()}
      {#if footer}<div class="foot">{@render footer()}</div>{/if}
    </div>
  </div>
{/if}

<style>
  .scrim {
    position: fixed;
    inset: 0;
    z-index: 50;
    display: flex;
    align-items: center;
    justify-content: center;
    padding: var(--space-6);
    background: var(--scrim);
    overflow-y: auto;
  }
  .modal {
    width: 100%;
    max-width: 480px;
    display: flex;
    flex-direction: column;
    gap: var(--space-4);
    padding: var(--space-6);
    margin: auto;
    background: var(--surface-raised);
    border-radius: var(--radius-xl);
    box-shadow: var(--shadow-overlay);
    color: var(--ink);
    font-size: 14px;
    line-height: 20px;
  }
  .modal:focus {
    outline: none;
  }
  .head {
    display: flex;
    align-items: flex-start;
    gap: var(--space-3);
  }
  .heading {
    flex: 1;
    min-width: 0;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: 14px;
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .ico.danger {
    background: var(--danger-tint);
    color: var(--danger);
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .desc {
    margin: 4px 0 0;
    color: var(--ink-muted);
  }
  .foot {
    display: flex;
    justify-content: flex-end;
    gap: var(--space-2);
    flex-wrap: wrap;
  }
  .scrim.sheet {
    padding: 0;
    justify-content: flex-end;
    align-items: stretch;
    overflow: hidden;
    background: color-mix(in srgb, var(--scrim) 55%, transparent);
  }
  .modal.sheet {
    max-width: 440px;
    height: 100%;
    margin: 0;
    padding: var(--space-5) var(--space-6);
    border-radius: 0;
    animation: slide-in 0.18s ease-out;
  }
  .sheet .foot {
    padding-top: var(--space-4);
    border-top: 1px solid var(--border);
  }
  @keyframes slide-in {
    from {
      transform: translateX(32px);
      opacity: 0;
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .modal.sheet {
      animation: none;
    }
  }
  @media (max-width: 639px) {
    .scrim:not(.sheet) {
      padding: var(--space-4);
    }
    .modal {
      padding: var(--space-5);
    }
    .modal.sheet {
      max-width: none;
    }
    .foot {
      flex-direction: column-reverse;
    }
    .foot > :global(*) {
      width: 100%;
    }
  }
</style>
