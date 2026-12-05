<!--
  @component
  Speed test controls (#61, #309): while the test of `iface` runs, its progress, phase and Stop; else the
  Run button (disabled while another line is being tested) and, with `uses`, the server and the data it
  takes. Shared by QoS / SQM and Internet; the run itself is `speedtestRun()`.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import { dataSize, type SpeedtestRun } from './run.svelte';

  interface Props {
    run: SpeedtestRun;
    /** The line this control tests; undefined = the main line (any run counts as its own). */
    iface?: string;
    /** Button label (default "Run speed test"). */
    label?: string;
    /** Accessible name of the button when the label is shared by several lines. */
    ariaLabel?: string;
    /** Show the server and the data the test uses. */
    uses?: boolean;
    disabled?: boolean;
    /** Every run shows here, whatever its line (QoS: one control for the whole router). */
    anyLine?: boolean;
    variant?: 'primary' | 'secondary';
    size?: 'sm' | 'md';
  }

  let {
    run,
    iface,
    label,
    ariaLabel,
    uses = false,
    disabled = false,
    anyLine = false,
    variant = 'primary',
    size = 'md',
  }: Props = $props();

  const s = $derived(run.status);
  const mine = $derived(anyLine || iface === undefined || s?.iface === iface);
</script>

{#if s?.state === 'running' && mine}
  <div class="running" aria-live="polite">
    <Meter value={s.progress} label={t('qos.test.progress')} />
    <span class="small">{t(`qos.test.phase.${s.phase ?? 'starting'}`)}</span>
    <Button variant="secondary" size="sm" onclick={() => void run.cancel()}>{t('qos.test.cancel')}</Button>
  </div>
{:else}
  <div class="actions">
    <Button
      {variant}
      icon="qos"
      {size}
      aria-label={ariaLabel}
      disabled={disabled || run.starting || run.running}
      onclick={() => void run.start(iface)}
    >
      {label ?? t('qos.test.run')}
    </Button>
    {#if uses && s}
      <span class="muted small">
        {t('qos.test.uses', { server: s.server, size: dataSize(s.estimate.bytes) })}
      </span>
    {/if}
  </div>
  {#if s?.state === 'failed' && mine}
    <p class="error" role="alert">{t('qos.test.failedRun')}</p>
  {/if}
{/if}

<style>
  .running {
    display: flex;
    flex-direction: column;
    gap: 8px;
    align-items: flex-start;
  }
  .running :global(.meter) {
    width: 100%;
  }
  .actions {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 10px 14px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 13px;
  }
</style>
