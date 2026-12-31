<!--
  @component
  "Change zone rules": one switch per From → To pair (fw4 forwardings). Save stages the changed pairs as
  one change set in safe apply.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import type { Configs, Matrix, Zone } from './model';
  import { matrixOps, pairKey } from './ops';
  import { stage } from './stage';

  interface Props {
    cfg: Configs;
    zones: Zone[];
    matrix: Matrix;
    onclose: () => void;
  }
  let { cfg, zones, matrix, onclose }: Props = $props();

  const initial = untrack(() =>
    Object.fromEntries(
      zones.flatMap((a) =>
        zones
          .filter((b) => b !== a)
          .map((b) => [pairKey(a.name, b.name), matrix.get(a.name, b.name).allowed]),
      ),
    ),
  );
  let want = $state<Record<string, boolean>>({ ...initial });
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const changed = $derived(Object.fromEntries(Object.entries(want).filter(([k, v]) => initial[k] !== v)));
  const opensInternet = $derived(
    zones.some(
      (a) =>
        a.internet &&
        zones.some((b) => !b.internet && want[pairKey(a.name, b.name)] && !initial[pairKey(a.name, b.name)]),
    ),
  );

  async function save() {
    busy = true;
    failure = await stage(matrixOps(cfg, changed, zones), t('firewall.zones.label'));
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={t('firewall.zones.title')}
  description={t('firewall.zones.text')}
  onClose={onclose}
  {busy}
  width={640}
>
  <div class="groups">
    {#each zones as a (a.name)}
      <fieldset>
        <legend>
          <RoleTag role={a.role}>{a.label}</RoleTag><span class="sr-only">
            {t('firewall.zones.from', { zone: a.label })}
          </span>
        </legend>
        {#each zones.filter((b) => b !== a) as b (b.name)}
          {const k = $derived(pairKey(a.name, b.name))}
          {const locked = $derived(matrix.get(a.name, b.name).locked)}
          <Toggle
            label={t('firewall.zones.to', { zone: b.label })}
            description={locked ? t('firewall.zones.locked') : undefined}
            disabled={locked || busy}
            bind:checked={want[k]!}
          />
        {/each}
      </fieldset>
    {/each}
  </div>
  {#if opensInternet}
    <Banner tone="warning" flat>{t('firewall.zones.inWarning')}</Banner>
  {/if}
  {#if failure}
    <Banner tone="danger" title={t('firewall.saveFailed')} flat>{failure}</Banner>
  {/if}
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" onclick={save} disabled={busy || !Object.keys(changed).length}>
      {t('firewall.save')}
    </Button>
  {/snippet}
</Modal>

<style>
  .groups {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 240px), 1fr));
    gap: 12px;
  }
  fieldset {
    margin: 0;
    padding: 10px 14px 6px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    min-width: 0;
  }
  legend {
    padding: 0 4px;
  }
</style>
