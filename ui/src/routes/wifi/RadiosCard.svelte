<!--
  @component
  The radios: band, devices, current channel, width and power, with a channel (Auto or a fixed one, the
  allowed channels from the advisor) and a width per radio. Save stages the changed radios together.
-->
<script lang="ts">
  import type { WifiAdvice } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import { stage } from '../internet/stage';
  import { bandLabel, tn } from './format';
  import { fullPowerOps, radioOps, widthsFor, type Configs, type Radio } from './model';

  interface Props {
    cfg: Configs;
    radios: Radio[];
    advice: WifiAdvice[];
    /** Live channel per radio (`auto` shows "Auto (now 44)"). */
    live: Record<string, number | undefined>;
    devices: Record<string, number>;
  }

  let { cfg, radios, advice, live, devices }: Props = $props();

  // svelte-ignore state_referenced_locally
  let channel = $state<Record<string, string>>(Object.fromEntries(radios.map((r) => [r.section, r.channel])));
  // svelte-ignore state_referenced_locally
  let width = $state<Record<string, string>>(
    Object.fromEntries(radios.map((r) => [r.section, String(r.width)])),
  );
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const country = $derived(radios.find((r) => r.country)?.country);
  const ops = $derived(
    radios.flatMap((r) => radioOps(cfg, r, channel[r.section] ?? r.channel, +(width[r.section] ?? r.width))),
  );

  function channels(r: Radio) {
    const a = advice.find((x) => x.radio === r.section);
    const list = a?.channels.length ? a.channels.map((c) => c.channel) : [];
    const set = [...new Set([...list, ...(r.channel !== 'auto' ? [+r.channel] : [])])].sort((x, y) => x - y);
    const now = live[r.section];
    return [
      { value: 'auto', label: now ? t('wifi.radio.autoNow', { channel: now }) : t('wifi.radio.auto') },
      ...set.map((c) => {
        const dfs = a?.channels.find((x) => x.channel === c)?.dfs;
        return { value: String(c), label: dfs ? t('wifi.radio.dfs', { channel: c }) : String(c) };
      }),
    ];
  }

  function summary(r: Radio): string {
    const ch = r.channel === 'auto' ? live[r.section] : +r.channel;
    const parts = [
      ch ? t('wifi.radio.channel', { channel: ch }) : t('wifi.radio.auto'),
      t('wifi.radio.mhz', { width: r.width }),
      r.txpower ? t('wifi.radio.dbm', { power: r.txpower }) : t('wifi.radio.autoPower'),
    ];
    return parts.join(' · ');
  }

  /** channel plan (#356): undoes a lowered power. */
  async function fullPower(r: Radio) {
    busy = true;
    failure = await stage(fullPowerOps(cfg, r), t('wifi.label.fullPower', { band: bandLabel(r.band) }));
    busy = false;
  }

  async function save() {
    busy = true;
    failure = await stage(ops, t('wifi.label.radios'));
    busy = false;
  }
</script>

<Card title={t('wifi.radios.title')} meta={country ? t('wifi.radios.country', { country }) : undefined}>
  <div class="list" id="wifi-channel">
    {#each radios as r (r.section)}
      <div class="radio">
        <div class="info">
          <span class="name">
            <strong>{bandLabel(r.band)}</strong>
            <span class="muted num">{tn('wifi.devices', devices[r.section] ?? 0)}</span>
          </span>
          <span class="muted small num">{r.disabled ? t('wifi.radio.off') : summary(r)}</span>
          {#if r.txpower && !r.disabled}
            <span>
              <Button
                variant="ghost"
                size="sm"
                disabled={busy}
                aria-label={t('wifi.radio.fullPowerOf', { band: bandLabel(r.band) })}
                onclick={() => fullPower(r)}
              >
                {t('wifi.radio.fullPower')}
              </Button>
            </span>
          {/if}
        </div>
        <Select
          class="sel"
          label={t('wifi.radio.channelLabel', { band: bandLabel(r.band) })}
          options={channels(r)}
          bind:value={channel[r.section]}
        />
        <Select
          class="sel"
          label={t('wifi.radio.widthLabel', { band: bandLabel(r.band) })}
          options={widthsFor(r).map((w) => ({ value: String(w), label: t('wifi.radio.mhz', { width: w }) }))}
          bind:value={width[r.section]}
        />
      </div>
    {/each}
  </div>
  <p class="muted small">{t('wifi.radios.note')}</p>
  {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
  <div class="foot">
    <Button variant="primary" onclick={save} disabled={busy || !ops.length}>{t('wifi.radios.save')}</Button>
  </div>
</Card>

<style>
  .list {
    display: flex;
    flex-direction: column;
    scroll-margin-top: 80px;
  }
  .radio {
    display: flex;
    align-items: flex-end;
    flex-wrap: wrap;
    gap: 12px 16px;
    padding: 14px 0;
    border-top: 1px solid var(--border);
  }
  .radio:first-child {
    border-top: 0;
    padding-top: 0;
  }
  .info {
    flex: 0 0 180px;
    display: flex;
    flex-direction: column;
    gap: 4px;
    align-self: center;
  }
  .name {
    display: flex;
    align-items: baseline;
    gap: 8px;
  }
  .name strong {
    font-size: 15px;
  }
  .radio :global(.sel) {
    flex: 1 1 140px;
    min-width: 0;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 12px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .foot {
    display: flex;
    justify-content: flex-end;
  }
  @media (max-width: 639.98px) {
    .info {
      flex-basis: 100%;
    }
  }
</style>
