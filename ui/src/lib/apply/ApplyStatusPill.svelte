<!--
  @component
  Apply status in the top bar (shell `status` slot): "2 pending", "Applying", "Confirm · 42 s", "Reverting".
  Renders nothing when there is nothing to apply. Pressing it opens the review (pending) or moves to Keep changes.
-->
<script lang="ts">
  import type { ApplyState } from '$api';
  import { t } from '$i18n';

  interface Props {
    state: ApplyState;
    /** Staged changes. */
    pending?: number;
    secondsLeft?: number;
    onclick?: () => void;
  }

  let { state, pending = 0, secondsLeft = 0, onclick }: Props = $props();

  const view = $derived.by(() => {
    if (state === 'applying') return { tone: 'info', text: t('apply.pill.applying') };
    if (state === 'confirming')
      return { tone: 'accent', text: t('apply.pill.confirming', { n: secondsLeft }) };
    if (state === 'rolling-back') return { tone: 'danger', text: t('apply.pill.rollingBack') };
    if (state === 'staged' && pending > 0)
      return {
        tone: 'warning',
        text: t(pending === 1 ? 'apply.pill.pending.one' : 'apply.pill.pending.other', { n: pending }),
      };
    return null;
  });
</script>

{#if view}
  <button type="button" class={['pill', view.tone]} {onclick} data-apply-pill>
    <span class="dot" aria-hidden="true"></span>{view.text}
  </button>
{/if}

<style>
  .pill {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    min-height: var(--touch-target);
    padding: 0 12px;
    border: 0;
    border-radius: var(--radius-pill);
    background: transparent;
    font: inherit;
    font-size: 13px;
    font-weight: 600;
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
    cursor: pointer;
    /* The visible pill is 28 px; the button stays a 44 px target. */
    background-image: linear-gradient(var(--pill-bg), var(--pill-bg));
    background-size: 100% 28px;
    background-position: center;
    background-repeat: no-repeat;
    color: var(--pill-ink);
  }
  .pill:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: -6px;
  }
  .dot {
    width: 7px;
    height: 7px;
    border-radius: 50%;
    background: currentColor;
  }
  .warning {
    --pill-bg: var(--warning-tint);
    --pill-ink: var(--warning);
  }
  .info,
  .accent {
    --pill-bg: var(--accent-tint);
    --pill-ink: var(--accent-ink);
  }
  .danger {
    --pill-bg: var(--danger-tint);
    --pill-ink: var(--danger);
  }
  .accent .dot,
  .info .dot {
    animation: pulse 1.2s ease-in-out infinite;
  }
  @keyframes pulse {
    50% {
      opacity: 0.3;
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .dot {
      animation: none !important;
    }
  }
</style>
