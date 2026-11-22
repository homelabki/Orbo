<!--
  @component
  The safe-apply confirmation (design system ApplyBanner, board ApplyFlow › 2 and 3): countdown ring with the
  router's seconds left, the four health checks, Revert now and Keep changes. Not dismissible: only Keep changes
  confirms; the timer running out, Revert now or a failed check put the previous settings back.
  Variants: `applying` (no buttons yet), `confirming`, a failed check / `rolling-back` (danger, no buttons while
  rolling back), `foreign` (another session's change set: only it can keep it) and `lost` (no contact with the
  router: explain that it reverts by itself).
-->
<script lang="ts">
  import type { HealthCheck } from '$api';
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import { checkName, checkText } from './format';

  interface Props {
    phase: 'applying' | 'confirming' | 'rolling-back';
    secondsLeft: number;
    /** Rollback timeout, seconds: the full ring. */
    total?: number;
    checks?: HealthCheck[];
    /** The change set belongs to another session: no Keep or Revert. */
    foreign?: boolean;
    /** No contact with the router. */
    lost?: boolean;
    busy?: 'keep' | 'revert' | null;
    onKeep?: () => void;
    onRevert?: () => void;
    class?: string;
  }

  let {
    phase,
    secondsLeft,
    total = 60,
    checks = [],
    foreign = false,
    lost = false,
    busy = null,
    onKeep,
    onRevert,
    class: cls,
  }: Props = $props();

  const C = 2 * Math.PI * 20;
  const failed = $derived(checks.find((c) => c.status === 'fail'));
  const tone = $derived(phase === 'rolling-back' || failed ? 'danger' : foreign ? 'info' : 'accent');
  const showActions = $derived(phase === 'confirming' && !foreign);
  const ratio = $derived(
    phase === 'applying' ? 1 : Math.min(1, Math.max(0, secondsLeft / Math.max(1, total))),
  );
  const GLYPH = { ok: '✓', pending: '…', fail: '✕', skipped: '–' } as const;

  // One stable sentence for screen readers when the banner appears (the visible countdown is not live).
  const announce = $derived(
    phase === 'applying'
      ? t('apply.applying')
      : failed || phase === 'rolling-back'
        ? `${t('apply.failing.title')} ${t('apply.failing.body', { check: failed ? checkName(failed.id) : '' })}`
        : foreign
          ? t('apply.foreign.title')
          : t('apply.confirm.announce', { n: total }),
  );
</script>

<div class={['apply', tone, cls]} role="region" aria-label={t('apply.region')} data-phase={phase}>
  <div class="dial" aria-hidden="true">
    <svg viewBox="0 0 48 48" class={[phase === 'applying' && 'spin']}>
      <circle class="track" cx="24" cy="24" r="20" />
      <circle
        class="bar"
        cx="24"
        cy="24"
        r="20"
        stroke-dasharray={phase === 'applying' ? `${C * 0.25} ${C}` : C}
        stroke-dashoffset={phase === 'applying' ? 0 : C * (1 - ratio)}
      />
    </svg>
    {#if phase !== 'applying'}<span class="n">{secondsLeft}</span>{/if}
  </div>

  <div class="body">
    <p class="text">
      {#if phase === 'applying'}
        <span class="title">{t('apply.applying')}</span>
        {t('apply.applyingBody')}
      {:else if failed || phase === 'rolling-back'}
        <span class="title">{t('apply.failing.title')}</span>
        {t('apply.failing.body', { check: failed ? checkName(failed.id) : '' })}
      {:else if foreign}
        <span class="title">{t('apply.foreign.title')}</span>
        {t('apply.foreign.body', { n: secondsLeft })}
      {:else}
        <span class="title">{t('apply.confirm.title')}</span>
        {t('apply.confirm.body', { n: secondsLeft })}
      {/if}
    </p>
    {#if checks.length}
      <ul class="checks">
        {#each checks as c (c.id)}
          <li class={c.status} title={c.status === 'skipped' ? checkText(c) : undefined}>
            <span aria-hidden="true">{GLYPH[c.status]} {checkName(c.id)}</span>
            <span class="sr-only">{checkText(c)}</span>
          </li>
        {/each}
      </ul>
    {/if}
    {#if lost}
      <p class="lost">{secondsLeft > 0 ? t('apply.lost') : t('apply.lostExpired')}</p>
    {/if}
  </div>

  {#if showActions}
    <div class="actions">
      <Button variant="danger-quiet" onclick={() => onRevert?.()} disabled={busy !== null}>
        {t('apply.revert')}
      </Button>
      <Button variant="primary" onclick={() => onKeep?.()} disabled={busy !== null} data-apply-keep>
        {t('apply.keep')}
      </Button>
    </div>
  {/if}
  <span class="sr-only" aria-live="polite">{announce}</span>
</div>

<style>
  .apply {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: var(--space-3) var(--space-4);
    padding: 12px 16px;
    border: 1px solid var(--accent);
    border-radius: var(--radius-lg);
    background: var(--surface-raised);
    box-shadow: var(--shadow-overlay);
    color: var(--ink);
  }
  .apply.danger {
    border-color: var(--danger);
    --ring: var(--danger);
    --ring-track: var(--danger-tint);
  }
  .apply.info {
    border-color: var(--border-strong, var(--border));
  }
  .dial {
    position: relative;
    width: 48px;
    height: 48px;
    flex-shrink: 0;
  }
  svg {
    width: 48px;
    height: 48px;
    transform: rotate(-90deg);
  }
  .spin {
    animation: spin 1.1s linear infinite;
  }
  @keyframes spin {
    to {
      transform: rotate(270deg);
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .spin {
      animation: none;
    }
  }
  circle {
    fill: none;
    stroke-width: 5;
  }
  .track {
    stroke: var(--ring-track, var(--accent-tint));
  }
  .bar {
    stroke: var(--ring, var(--accent));
    stroke-linecap: round;
    transition: stroke-dashoffset 0.25s linear;
  }
  .n {
    position: absolute;
    inset: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 13px;
    font-weight: 700;
    font-variant-numeric: tabular-nums;
    color: var(--accent-ink);
  }
  .danger .n {
    color: var(--danger);
  }
  .body {
    flex: 1 1 260px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .text {
    margin: 0;
    line-height: 20px;
  }
  .title {
    font-weight: 600;
    margin-right: 0.3em;
  }
  .checks {
    display: flex;
    flex-wrap: wrap;
    gap: 4px 12px;
    margin: 0;
    padding: 0;
    list-style: none;
    font-size: 12px;
    color: var(--ink-muted);
  }
  .checks .ok {
    color: var(--success);
    font-weight: 600;
  }
  .checks .fail {
    color: var(--danger);
    font-weight: 600;
  }
  .checks .skipped {
    text-decoration: line-through;
  }
  .lost {
    margin: 0;
    font-size: 13px;
    color: var(--warning);
  }
  .actions {
    display: flex;
    gap: var(--space-2);
    flex-wrap: wrap;
    margin-left: auto;
  }
  @media (max-width: 639.98px) {
    .actions {
      width: 100%;
    }
    .actions > :global(*) {
      flex: 1;
    }
  }
</style>
