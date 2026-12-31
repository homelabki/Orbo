<!--
  @component
  The address of an uplink as the Internet sees it (#426), on its card: what the line's own address already
  tells, then, once looked up, the provider, the address block, the name and roughly where it is. The
  service is named next to the button; nothing is sent before it is pressed or the switch is on.
-->
<script lang="ts">
  import type { WanStatus } from '$api';
  import { t } from '$i18n';
  import { readOnly } from '$lib/access.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { kindOf, place, problem, provider, serviceName, when } from './pubip';
  import type { PublicAddresses } from './pubip.svelte';

  interface Props {
    uplink: WanStatus;
    /** The uplink's name, for the button's label. */
    name: string;
    addresses: PublicAddresses;
    /** Show the automatic mode's switch (on one card: it is for every line). */
    settings?: boolean;
  }

  let { uplink, name, addresses, settings = false }: Props = $props();

  const status = $derived(addresses.status);
  const line = $derived(status?.lines.find((l) => l.interface === uplink.interface));
  const result = $derived(line?.result);
  const kind = $derived(kindOf(uplink, result));
  const service = $derived(serviceName(status?.service ?? ''));
  const error = $derived(line ? problem(line) : null);
  const rows = $derived.by(() => {
    if (!result) return [];
    const { ipv4, ipv6 } = result;
    const both = (k: 'prefix' | 'name') => [ipv4?.[k], ipv6?.[k]].filter((v) => v !== undefined).join(', ');
    return (
      [
        ['ipv4', ipv4?.ip],
        ['ipv6', ipv6?.ip],
        ['provider', provider(result)],
        [result.place?.registered ? 'registered' : 'place', place(result.place)],
        ['prefix', both('prefix')],
        ['name', both('name')],
      ] as const
    ).filter((r) => r[1]);
  });
</script>

{#if status && line && uplink.up}
  <section class="pubip" aria-label={t('internet.pubip.titleOf', { name })}>
    <div class="top">
      <strong>{t('internet.pubip.title')}</strong>
      {#if kind !== 'none'}
        <Badge tone={kind === 'public' ? 'success' : 'neutral'}>{t(`internet.pubip.kind.${kind}`)}</Badge>
      {/if}
      <span class="button">
        <Button
          size="sm"
          disabled={line.running || addresses.busy || readOnly()}
          onclick={() => addresses.lookup(uplink.interface)}
          aria-label={t(result ? 'internet.pubip.againOf' : 'internet.pubip.lookupOf', { name })}
        >
          {t(
            line.running
              ? 'internet.pubip.running'
              : result
                ? 'internet.pubip.again'
                : 'internet.pubip.lookup',
          )}
        </Button>
      </span>
    </div>
    {#if kind === 'cgnat' || kind === 'private'}
      <p class="muted">{t(`internet.pubip.about.${kind}`)}</p>
    {/if}
    <div aria-live="polite" class="live">
      {#if error && !line.running}<p class="warn">{error}</p>{/if}
      {#if result}
        {#if line.changed}<p class="warn">{t('internet.pubip.changed')}</p>{/if}
        {#if result.elsewhere}
          <p class="warn">
            {t('internet.pubip.elsewhere', {
              family: result.elsewhere.map((f) => (f === 'ipv4' ? 'IPv4' : 'IPv6')).join(', '),
            })}
          </p>
        {/if}
        {#if result.via}<p class="muted">{t('internet.pubip.via', { device: result.via })}</p>{/if}
        {#if rows.length}
          <dl>
            {#each rows as [key, value] (key)}
              <div>
                <dt>{t(`internet.pubip.row.${key}`)}</dt>
                <dd>{value}</dd>
              </div>
            {/each}
          </dl>
        {/if}
        {#if result.partial}<p class="muted">{t('internet.pubip.partial')}</p>{/if}
      {/if}
    </div>
    <p class="muted">
      {#if result}
        {t('internet.pubip.source', { service, when: when(result.at) })}
        {#if result.place && !result.place.registered}{t('internet.pubip.approximate')}{/if}
      {:else}
        {t('internet.pubip.privacy', { service })}
      {/if}
    </p>
    {#if settings}
      <Toggle
        label={t('internet.pubip.auto')}
        description={t('internet.pubip.autoText', { service })}
        bind:checked={() => status.auto, (on) => void addresses.setAuto(on)}
        disabled={addresses.busy}
      />
    {/if}
  </section>
{/if}

<style>
  .pubip,
  .live {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .pubip {
    border-top: 1px solid var(--border);
    padding-top: 12px;
    font-size: 13px;
  }
  .live:empty {
    display: none;
  }
  .top {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 10px;
  }
  .button {
    margin-left: auto;
  }
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 12px;
  }
  .warn {
    color: var(--warning);
  }
  dl {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 180px), 1fr));
    gap: 10px 16px;
    margin: 0;
  }
  dt {
    color: var(--ink-muted);
  }
  dd {
    margin: 0;
    font-weight: 600;
    overflow-wrap: anywhere;
    font-variant-numeric: tabular-nums;
  }
</style>
