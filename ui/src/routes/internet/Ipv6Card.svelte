<!--
  @component
  IPv6 on the main uplink (`network.wan6`), the prefix size to ask for, and whether home devices get IPv6.
-->
<script lang="ts">
  import type { WanOverview } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { uplinkName } from './format';
  import { build, ipv6Ops, PREFIXES, readIpv6, type Configs, type Ipv6Settings } from './ops';
  import { stage } from './stage';

  interface Props {
    cfg: Configs;
    overview: WanOverview;
  }

  let { cfg, overview }: Props = $props();

  const saved = $derived(readIpv6(cfg));
  let enabled = $state(false);
  let reqprefix = $state<Ipv6Settings['reqprefix']>('auto');
  let lan = $state(false);
  let base = '';
  function reset() {
    ({ enabled, reqprefix, lan } = saved);
    base = JSON.stringify(saved);
  }
  $effect(() => {
    if (JSON.stringify(saved) !== base) reset();
  });

  const draft = $derived<Ipv6Settings>({ enabled, reqprefix, lan });
  const dirty = $derived(JSON.stringify(draft) !== JSON.stringify(saved));
  let failure = $state<string | null>(null);
  let busy = $state(false);

  // Free (#425): IPv4 travels over it, and the line decides on the prefix.
  const carrier = $derived(cfg.orbo?.provider_wan?.provider === 'free');
  const wan = $derived(overview.uplinks.find((u) => u.interface === 'wan'));
  const prefix = $derived(wan?.ipv6_prefix ? `${wan.ipv6_prefix.address}/${wan.ipv6_prefix.mask}` : null);
  const options = PREFIXES.map((p) => ({
    value: p,
    label: p === 'auto' ? t('internet.ipv6.prefixAuto') : t('internet.ipv6.prefixSize', { n: p }),
  }));

  async function save() {
    busy = true;
    failure = await stage(
      build(cfg, (o) => ipv6Ops(o, draft)),
      t('internet.label.ipv6'),
    );
    busy = false;
  }

  function cancel() {
    failure = null;
    reset();
  }
</script>

<Card
  title={t('internet.ipv6.title')}
  meta={t('internet.ipv6.on', { name: uplinkName('wan', cfg, overview) })}
>
  <Toggle
    label={t('internet.ipv6.toggle')}
    description={t(carrier ? 'internet.ipv6.carrier' : 'internet.ipv6.text')}
    disabled={carrier}
    bind:checked={enabled}
  />
  {#if enabled}
    <div class="set">
      <div class="set-text">
        <strong>{t('internet.ipv6.prefix')}</strong>
        <span class="desc">
          {#if prefix}
            {t('internet.ipv6.delegated')} <span class="mono">{prefix}</span>
          {:else}
            {t('internet.ipv6.noPrefix')}
          {/if}
        </span>
      </div>
      {#if !carrier}
        <Select label={t('internet.ipv6.prefixLabel')} {options} bind:value={reqprefix} class="prefix" />
      {/if}
    </div>
    <div class="line">
      <Toggle label={t('internet.ipv6.lan')} description={t('internet.ipv6.lanText')} bind:checked={lan} />
    </div>
  {/if}
  {#if dirty || failure}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
    <div class="bar">
      <Button onclick={cancel} disabled={busy}>{t('common.cancel')}</Button>
      <Button variant="primary" onclick={save} disabled={busy || !dirty}>{t('internet.stage')}</Button>
    </div>
  {/if}
</Card>

<style>
  .set {
    display: flex;
    align-items: flex-end;
    flex-wrap: wrap;
    gap: 12px 24px;
    padding-top: 14px;
    border-top: 1px solid var(--border);
  }
  .set-text {
    flex: 1 1 200px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
    align-self: center;
  }
  .set :global(.prefix) {
    width: 240px;
    max-width: 100%;
  }
  .desc {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .mono {
    font-family: var(--font-mono);
    color: var(--ink);
    overflow-wrap: anywhere;
  }
  .line {
    border-top: 1px solid var(--border);
    padding-top: 4px;
  }
  .bar {
    display: flex;
    justify-content: flex-end;
    gap: 8px;
  }
</style>
