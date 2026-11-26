<!--
  @component
  DMZ (#51): send every unrequested connection from the internet to one device. The device picker is off
  until the switch is on; a change stages one change set in safe apply (switch on with a remembered device,
  a device picked, or off). Always shows the warning, and names the router's own services the DMZ takes.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Select from '$lib/components/Select.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { dmzOps, dmzTakes, readDmz } from './dmz';
  import type { Device } from './forwards';
  import type { Configs, Zone } from './model';
  import { stage } from './stage';

  let { cfg, zones, devices }: { cfg: Configs; zones: Zone[]; devices: Device[] } = $props();

  const dmz = $derived(readDmz(cfg, zones));
  /** Switched on here, no device chosen yet (nothing staged until one is). */
  let draft = $state(false);
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const on = $derived(!!dmz?.enabled || draft);
  const ip = $derived(draft ? '' : (dmz?.destIp ?? ''));
  const device = $derived(devices.find((d) => d.ip === dmz?.destIp));
  const takes = $derived(dmzTakes(cfg, dmz?.src));

  const options = $derived([
    ...(ip === '' ? [{ value: '', label: t('firewall.pf.pickDevice'), disabled: true }] : []),
    ...(ip && !devices.some((d) => d.ip === ip)
      ? [{ value: ip, label: `${t('firewall.pf.unknownDevice')} (${ip})` }]
      : []),
    ...devices.map((d) => ({ value: d.ip, label: `${d.name} (${d.ip})` })),
  ]);
  const meta = $derived(
    dmz?.enabled
      ? t('firewall.dmz.metaOn', { device: device?.name ?? dmz.destIp })
      : t('firewall.dmz.metaOff'),
  );

  async function commit(want: { on: boolean; ip: string }) {
    busy = true;
    failure = await stage(dmzOps(cfg, zones, dmz, want), t('firewall.dmz.label'));
    busy = false;
    if (!failure) draft = false;
  }

  function toggle(e: Event) {
    const checked = (e.currentTarget as HTMLInputElement).checked;
    failure = null;
    if (!checked) {
      draft = false;
      if (dmz?.enabled) void commit({ on: false, ip: '' });
    } else if (dmz?.destIp) {
      void commit({ on: true, ip: dmz.destIp });
    } else {
      draft = true;
    }
  }

  function pick(e: Event) {
    const v = (e.currentTarget as HTMLSelectElement).value;
    if (v) void commit({ on: true, ip: v });
  }
</script>

<div id="dmz" class="anchor" tabindex="-1">
  <Card title={t('firewall.dmz.title')} {meta}>
    <Toggle label={t('firewall.dmz.toggle')} checked={on} disabled={busy} onchange={toggle} />
    <Select
      label={t('firewall.dmz.device')}
      {options}
      value={ip}
      disabled={!on || busy}
      hint={on ? undefined : t('firewall.dmz.hint')}
      onchange={pick}
    />
    <div class="warn" role="note">
      <span class="ico"><Icon name="alert" size={18} /></span>
      <span>
        {t('firewall.dmz.warning')}
        {#if takes.length}
          {t('firewall.dmz.takes', { services: takes.join(', ') })}
        {/if}
      </span>
    </div>
    {#if failure}
      <Banner tone="danger" title={t('firewall.saveFailed')} flat>{failure}</Banner>
    {/if}
  </Card>
</div>

<style>
  .anchor {
    display: flex;
    flex-direction: column;
    scroll-margin: 80px;
    outline: none;
  }
  .anchor > :global(*) {
    flex: 1;
  }
  .warn {
    display: flex;
    gap: 8px;
    align-items: flex-start;
    padding: 10px 12px;
    border-radius: var(--radius-md);
    background: var(--warning-tint);
    color: var(--ink);
    font-size: 13px;
    line-height: 18px;
  }
  .ico {
    color: var(--warning);
    display: flex;
    flex-shrink: 0;
  }
</style>
