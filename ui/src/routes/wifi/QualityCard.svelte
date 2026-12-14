<!--
  @component
  Wi-Fi quality of the devices (#355): how many have a good signal, and the ones that do not, with what is wrong
  in a few words and a link to their page. From the last 24 hours, on this router and the access points that follow it.
-->
<script lang="ts">
  import type { Client, WifiQuality } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Card from '$lib/components/Card.svelte';
  import { href } from '$lib/router.svelte';
  import { VERDICT_TONE } from '../clients/wifi-quality';
  import { bandLabel, tn } from './format';

  let { quality, clients }: { quality: WifiQuality; clients: Client[] } = $props();

  const MAX = 6;
  const nameOf = (mac: string) => clients.find((c) => c.mac === mac)?.name ?? mac;
  const judged = $derived(quality.devices.filter((d) => d.verdict));
  const poor = $derived(judged.filter((d) => ['weak', 'far', 'restless', 'spotty'].includes(d.verdict!)));
</script>

<Card title={t('wifi.quality.title')} meta={t('wifi.quality.day')}>
  {#if !judged.length}
    <p class="muted">{t('wifi.quality.early')}</p>
  {:else if !poor.length}
    <p>{tn('wifi.quality.allGood', judged.length)}</p>
  {:else}
    <p>{t('wifi.quality.some', { n: poor.length, count: judged.length })}</p>
    <ul>
      {#each poor.slice(0, MAX) as d (d.mac)}
        <li>
          <a href={href(`/clients/${d.mac}`)}>{nameOf(d.mac)}</a>
          <span class="muted small">
            {d.link.ap ? `${d.link.ap} · ` : ''}{bandLabel(d.link.band)} · {t('clients.wifi.dbm', {
              n: d.median,
            })}
          </span>
          <Badge tone={VERDICT_TONE[d.verdict!]}>{t(`clients.wifi.badge.${d.verdict}`)}</Badge>
        </li>
      {/each}
    </ul>
    {#if poor.length > MAX}<p class="muted small">{t('wifi.quality.more', { n: poor.length - MAX })}</p>{/if}
    <p class="muted small">{t('wifi.quality.hint')}</p>
  {/if}
</Card>

<style>
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  li {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 10px;
    padding: 8px 0;
    border-bottom: 1px solid var(--border);
  }
  a {
    flex: 1;
    min-width: 120px;
    overflow-wrap: anywhere;
    font-weight: 600;
  }
  @media (pointer: coarse) {
    a {
      display: inline-flex;
      align-items: center;
      min-height: var(--touch-target);
    }
  }
</style>
