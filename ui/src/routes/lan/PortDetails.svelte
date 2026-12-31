<!--
  @component
  One port of a switch (#401), under the panel: link, speed, network, live traffic and the devices behind it.
  `facts` and `actions` are where other features add theirs to the port (PoE power and its buttons, #402).
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import type { Client, PortInfo } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import { href } from '$lib/router.svelte';
  import { linkSpeed } from '$lib/units';
  import { bits } from '../dashboard/model';
  import { portName } from '../setup/ports/roles';
  import type { PortRate } from './rates';

  interface Props {
    port: PortInfo;
    /** The port's network, "Home". */
    net: string;
    rate?: PortRate;
    /** The devices behind the port. */
    devices?: Client[];
    facts?: { label: string; value: string }[];
    actions?: Snippet;
  }

  let { port: p, net, rate, devices = [], facts = [], actions }: Props = $props();

  const uid = $props.id();
  const SHOWN = 8;
  const rows = $derived([
    {
      label: t('lan.port.link'),
      value: p.carrier
        ? [linkSpeed(p.speed) || t('ports.linkUp'), p.duplex === 'half' ? t('lan.port.half') : '']
            .filter(Boolean)
            .join(' · ')
        : t('ports.noLink'),
    },
    { label: t('lan.port.network'), value: net },
    { label: t('lan.port.down'), value: p.carrier && rate ? bits(rate.down) : '—' },
    { label: t('lan.port.up'), value: p.carrier && rate ? bits(rate.up) : '—' },
    { label: t('lan.port.devices'), value: String(p.devices) },
    ...facts,
  ]);
</script>

<section class="port" aria-labelledby="{uid}-t" data-testid="port-details">
  <div class="head">
    <h3 id="{uid}-t">{t('setup.ports.pick', { label: p.label, name: portName(p) })}</h3>
    <RoleTag role={p.role}>{t(`setup.ports.tag.${p.role}`)}</RoleTag>
    {#if p.uplink}<Badge tone="info">{t('ports.uplink')}</Badge>{/if}
    {#if p.is_request_port}<Badge tone="info">{t('ports.here')}</Badge>{/if}
    {#if actions}<span class="actions">{@render actions()}</span>{/if}
  </div>
  <dl>
    {#each rows as r (r.label)}
      <div>
        <dt>{r.label}</dt>
        <dd>{r.value}</dd>
      </div>
    {/each}
  </dl>
  {#if devices.length}
    <ul aria-label={t('lan.port.devices')}>
      {#each devices.slice(0, SHOWN) as d (d.mac)}
        <li><a href={href(`/clients/${d.mac}`)}>{d.name}</a></li>
      {/each}
      {#if devices.length > SHOWN}
        <li>
          <Button variant="ghost" size="sm" href={href('/clients')}>
            {t('lan.port.more', { n: devices.length - SHOWN })}
          </Button>
        </li>
      {/if}
    </ul>
  {/if}
</section>

<style>
  .port {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .head {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  h3 {
    margin: 0;
    font-size: 15px;
    line-height: 22px;
  }
  .actions {
    margin-left: auto;
    display: inline-flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  dl {
    margin: 0;
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(130px, 1fr));
    gap: 10px;
  }
  dt {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  dd {
    margin: 0;
    font-weight: 600;
    font-variant-numeric: tabular-nums;
  }
  ul {
    margin: 0;
    padding: 0;
    list-style: none;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px 16px;
    font-size: 13px;
  }
  a {
    color: var(--accent-ink);
  }
  @media (pointer: coarse) {
    a {
      display: inline-flex;
      align-items: center;
      min-height: var(--touch-target);
    }
  }
</style>
