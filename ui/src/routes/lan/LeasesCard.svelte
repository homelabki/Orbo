<!--
  @component
  Fixed addresses (DHCP static leases): each device with its network, MAC and address; edit or remove one,
  or add a new one. Rows have the id `lease-<section>` that the search palette jumps to.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import { toast } from '$lib/toast.svelte';
  import { stage } from '../internet/stage';
  import { netTitle } from './format';
  import { tn } from '../wifi/format';
  import { networkOfIp, removeLeaseOps, type Configs, type Lease, type Network } from './model';

  interface Props {
    cfg: Configs;
    leases: Lease[];
    networks: Network[];
    onadd: () => void;
    onedit: (l: Lease) => void;
  }

  let { cfg, leases, networks, onadd, onedit }: Props = $props();

  async function remove(l: Lease) {
    const name = l.name || l.mac;
    const failure = await stage(removeLeaseOps(cfg, l.section), t('lan.label.leaseRemove', { name }));
    if (failure) toast({ tone: 'danger', title: t('lan.lease.removeFailed', { name }), body: failure });
  }
</script>

<Card title={t('lan.leases.title')} meta={tn('lan.leases.meta', leases.length)}>
  {#snippet action()}
    <Button variant="ghost" size="sm" icon="plus" onclick={onadd}>{t('lan.leases.add')}</Button>
  {/snippet}
  {#if leases.length}
    <ul class="list" aria-label={t('lan.leases.title')}>
      {#each leases as l (l.section)}
        {const n = $derived(networkOfIp(l.ip, networks))}
        {const name = $derived(l.name || l.mac)}
        <li id="lease-{l.section}" tabindex="-1">
          <div class="text">
            <span class="line">
              <strong>{name}</strong>
              {#if n}<RoleTag role={n.role}>{netTitle(n)}</RoleTag>{/if}
            </span>
            <span class="sub"><span class="mono">{l.mac}</span></span>
          </div>
          <strong class="num">{l.ip}</strong>
          <Button
            size="sm"
            variant="ghost"
            icon="settings"
            iconOnly
            aria-label={t('lan.leases.edit', { name })}
            onclick={() => onedit(l)}
          />
          <Button
            size="sm"
            variant="ghost"
            icon="close"
            iconOnly
            aria-label={t('lan.leases.remove', { name })}
            onclick={() => remove(l)}
          />
        </li>
      {/each}
    </ul>
  {:else}
    <p class="muted">{t('lan.leases.none')}</p>
  {/if}
</Card>

<style>
  .list {
    margin: 0;
    padding: 0;
    list-style: none;
  }
  li {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 10px 0;
    border-top: 1px solid var(--border);
    outline: none;
  }
  li:first-child {
    border-top: 0;
    padding-top: 0;
  }
  li:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 1px;
  }
  .line {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px;
  }
  .sub {
    overflow-wrap: anywhere;
    font-size: 12px;
    color: var(--ink-muted);
  }
  .mono {
    font-family: var(--font-mono);
  }
  .num {
    flex-shrink: 0;
    font-size: 13px;
    font-variant-numeric: tabular-nums;
  }
  .muted {
    margin: 0;
    color: var(--ink-muted);
  }
  @media (pointer: coarse) {
    li :global(.btn) {
      min-width: var(--touch-target);
      min-height: var(--touch-target);
    }
  }
</style>
