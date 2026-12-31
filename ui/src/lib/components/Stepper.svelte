<!--
  @component
  Progress through the setup wizard: "Step 3 of 8" and the list of steps (done, current, to do).
  With `onSelect`, done steps become buttons to go back; future steps cannot be chosen.
  `horizontal` is the compact bar for phones.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Icon from './Icon.svelte';

  interface Props {
    steps: string[];
    /** 0-based index of the current step. */
    current: number;
    orientation?: 'vertical' | 'horizontal';
    onSelect?: (index: number) => void;
    label?: string;
    class?: string;
  }

  let { steps, current, orientation = 'vertical', onSelect, label, class: cls }: Props = $props();

  const stepState = (i: number) => (i < current ? 'done' : i === current ? 'current' : 'todo');
</script>

<nav class={cls} aria-label={label ?? t('stepper.label')}>
  <span class="progress">{t('stepper.progress', { current: current + 1, total: steps.length })}</span>
  <ol class={['steps', orientation === 'horizontal' && 'h']}>
    {#each steps as step, i (i)}
      {const st = $derived(stepState(i))}
      <li class={['step', st]} aria-current={st === 'current' ? 'step' : undefined}>
        {#if orientation === 'horizontal'}
          <span class="bar"></span>
          <span>{step}</span>
        {:else if st === 'done' && onSelect}
          <button type="button" class="row" onclick={() => onSelect(i)}>
            <span class="dot">
              <Icon name="check" size={14} strokeWidth={2.6} label={t('common.done')} />
            </span>
            {step}
          </button>
        {:else}
          <span class="row">
            <span class="dot">
              {#if st === 'done'}
                <Icon name="check" size={14} strokeWidth={2.6} label={t('common.done')} />
              {:else}
                {i + 1}
              {/if}
            </span>
            {step}
          </span>
        {/if}
      </li>
    {/each}
  </ol>
</nav>

<style>
  .progress {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .steps {
    list-style: none;
    margin: 8px 0 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .step {
    border-radius: var(--radius-md);
    font-size: 14px;
    color: var(--ink-muted);
  }
  .row {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    min-height: 40px;
    padding: 0 10px;
    border: 0;
    border-radius: inherit;
    background: transparent;
    font: inherit;
    color: inherit;
    text-align: left;
  }
  button.row {
    cursor: pointer;
  }
  button.row:hover {
    background: var(--surface-sunken);
  }
  .dot {
    width: 26px;
    height: 26px;
    border-radius: 99px;
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 12px;
    font-weight: 700;
    border: 2px solid var(--border-strong);
    flex-shrink: 0;
  }
  .done {
    color: var(--ink);
  }
  .done .dot {
    background: var(--success-tint);
    border-color: var(--success-tint);
    color: var(--success);
  }
  .current {
    background: var(--accent-tint);
    color: var(--accent-ink);
    font-weight: 600;
  }
  .current .dot {
    background: var(--accent);
    border-color: var(--accent);
    color: var(--on-accent);
  }
  .h {
    flex-direction: row;
    gap: 6px;
  }
  .h .step {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
    background: transparent;
    font-size: 12px;
    line-height: 16px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .h .step:not(.current) > span:last-child {
    /* Only the current step's name fits on a phone; the others stay for screen readers. */
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
  }
  .bar {
    height: 4px;
    border-radius: 4px;
    background: var(--chart-grid);
  }
  .h .done .bar,
  .h .current .bar {
    background: var(--accent);
  }
  @media (pointer: coarse) {
    .row {
      min-height: var(--touch-target);
    }
  }
</style>
