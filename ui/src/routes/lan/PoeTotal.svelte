<!-- @component PoE (#402): the power all ports take together, against what the device can give. -->
<script lang="ts">
  import type { PoeStatus } from '$api';
  import { t } from '$i18n';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import { watts } from './poe';

  let { poe }: { poe: PoeStatus } = $props();

  const share = $derived(poe.used !== undefined && poe.budget ? (poe.used / poe.budget) * 100 : undefined);
  const text = $derived(
    poe.used === undefined
      ? t('lan.poe.total.unknown')
      : poe.budget
        ? t('lan.poe.total.of', { used: watts(poe.used), budget: watts(poe.budget) })
        : t('lan.poe.total.noBudget', { used: watts(poe.used) }),
  );
</script>

<div class="poe" data-testid="poe-total">
  <span class="line"><Icon name="bolt" size={16} /><strong>{t('lan.poe.total')}</strong> {text}</span>
  {#if share !== undefined}
    <Meter value={share} label={t('lan.poe.total')} tone={share >= 90 ? 'warning' : undefined} />
  {/if}
</div>

<style>
  .poe {
    display: flex;
    flex-direction: column;
    gap: 8px;
    font-size: 13px;
    font-variant-numeric: tabular-nums;
  }
  .line {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
  }
</style>
