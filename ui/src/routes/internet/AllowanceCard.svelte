<!--
  @component
  Data allowance (#363): per uplink, what was used of the monthly limit, when the count starts again, and
  the cut-off with its way out ("Allow until the reset").
-->
<script lang="ts">
  import type { AllowanceStatus, UplinkId, WanOverview } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import { dataAmount, resetDate, usedPct, usedTone, WARN_PCT } from './allowance';
  import AllowanceModal from './AllowanceModal.svelte';
  import { uplinkName } from './format';
  import type { Configs } from './ops';

  interface Props {
    status: AllowanceStatus;
    cfg: Configs;
    overview: WanOverview;
    /** The uplinks in the page's order. */
    order: string[];
    onlift: (id: UplinkId, lifted: boolean) => void;
    onsaved: (s: AllowanceStatus) => void;
    busy?: boolean;
  }

  let { status, cfg, overview, order, onlift, onsaved, busy = false }: Props = $props();

  let editing = $state<UplinkId | null>(null);
  const rows = $derived(
    [...status.uplinks].sort((a, b) => order.indexOf(a.interface) - order.indexOf(b.interface)),
  );
  const target = $derived(rows.find((r) => r.interface === editing));
  const name = (id: string) => uplinkName(id, cfg, overview);
</script>

<Card title={t('internet.allowance.title')} meta={t('internet.allowance.meta')}>
  {#each rows as r (r.interface)}
    {const pct = $derived(usedPct(r))}
    <div class="row" data-uplink={r.interface}>
      <div class="text">
        <span class="line">
          <strong>{name(r.interface)}</strong>
          {#if r.state === 'cut' || r.state === 'cutting'}
            <Badge tone="danger">{t(`internet.allowance.state.${r.state}`)}</Badge>
          {:else if r.state === 'lifted'}
            <Badge tone="warning">{t('internet.allowance.state.lifted')}</Badge>
          {:else if r.enabled && pct >= WARN_PCT}
            <Badge tone={pct >= 100 ? 'danger' : 'warning'}>
              {t(pct >= 100 ? 'internet.allowance.usedUp' : 'internet.allowance.almost')}
            </Badge>
          {/if}
        </span>
        {#if r.enabled}
          <span class="num">
            {t('internet.allowance.used', {
              used: dataAmount(r.used ?? 0),
              limit: dataAmount(r.limit ?? 0),
              pct,
            })}
          </span>
          <Meter
            value={pct}
            tone={usedTone(pct)}
            label={t('internet.allowance.meter', { name: name(r.interface) })}
          />
          <span class="muted small">
            {t(r.cutoff ? 'internet.allowance.resetCut' : 'internet.allowance.reset', {
              date: resetDate(r.end ?? 0),
            })}
          </span>
        {:else}
          <span class="muted small">{t('internet.allowance.none')}</span>
        {/if}
      </div>
      <div class="actions">
        {#if r.state === 'cut' || r.state === 'cutting'}
          <Button size="sm" variant="primary" disabled={busy} onclick={() => onlift(r.interface, true)}>
            {t('internet.allowance.lift')}
          </Button>
        {:else if r.state === 'lifted' && pct >= 100}
          <Button size="sm" disabled={busy} onclick={() => onlift(r.interface, false)}>
            {t('internet.allowance.unlift')}
          </Button>
        {/if}
        <Button
          size="sm"
          variant={r.enabled ? 'ghost' : 'secondary'}
          onclick={() => (editing = r.interface)}
          aria-label={t(r.enabled ? 'internet.allowance.editName' : 'internet.allowance.setName', {
            name: name(r.interface),
          })}
        >
          {t(r.enabled ? 'internet.edit' : 'internet.allowance.set')}
        </Button>
      </div>
    </div>
  {/each}
  {#if rows.some((r) => r.enabled)}
    <p class="muted tiny">{t('internet.allowance.differs')}</p>
    {#if !status.clock}
      <p class="muted tiny">{t('internet.allowance.clock')}</p>
    {/if}
  {/if}
</Card>

{#if target}
  <AllowanceModal
    allowance={target}
    name={name(target.interface)}
    onclose={() => (editing = null)}
    onsaved={(s) => {
      editing = null;
      onsaved(s);
    }}
  />
{/if}

<style>
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px 24px;
    padding: 12px 0;
    border-top: 1px solid var(--border);
  }
  .row:first-of-type {
    border-top: none;
    padding-top: 0;
  }
  .text {
    flex: 1 1 260px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .line {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px 10px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
</style>
