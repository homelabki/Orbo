<!--
  @component
  Port forwarding (#50): the forwards from the internet with an on/off switch, protocol, external port and the
  device they go to; "Add port forward" and Edit open the dialog. Switches stage right away in safe apply;
  turning one on is refused when its port is already taken. Rows have the id `rule-<section>` that the
  search palette jumps to.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Switch from '$lib/components/Switch.svelte';
  import ForwardModal from './ForwardModal.svelte';
  import {
    conflict,
    conflictText,
    protoLabel,
    readForwards,
    toggleOps,
    type Device,
    type Forward,
  } from './forwards';
  import type { Configs, Zone } from './model';
  import { stage } from './stage';
  import { backend, type WanStatus } from '$api';
  import { inRanges, portRanges } from '$lib/uplink/uplink';

  let { cfg, zones, devices }: { cfg: Configs; zones: Zone[]; devices: Device[] } = $props();

  const forwards = $derived(readForwards(cfg, zones));
  // Free (#425): a shared address has some of the ports only. Asked for on such a line only.
  const shares = $derived(['wan', 'wan2'].some((id) => cfg.orbo?.[`provider_${id}`]?.provider === 'free'));
  let shared = $state.raw<WanStatus[]>([]);
  $effect(() => {
    if (!shares) return void (shared = []);
    void backend.wan.status().then((r) => {
      if (r.ok) shared = r.data.uplinks.filter((u) => u.tunnel?.shared && u.tunnel.ports?.length);
    });
  });
  const lost = (ports: [number, number][]) =>
    forwards.filter((f) => f.enabled && !inRanges(f.ext, ports)).map((f) => f.name);

  const on = $derived(forwards.filter((f) => f.enabled).length);
  let dialog = $state<{ forward?: Forward } | null>(null);
  let failure = $state<string | null>(null);
  let busy = $state<string | null>(null);

  const deviceOf = (f: Forward) => devices.find((d) => d.ip === f.destIp);

  function stateLine(f: Forward): string {
    const d = deviceOf(f);
    if (!d) return t(f.enabled ? 'firewall.pf.state.onUnknown' : 'firewall.pf.state.offUnknown');
    if (!d.online) return t(f.enabled ? 'firewall.pf.state.onOffline' : 'firewall.pf.state.offOffline');
    return t(f.enabled ? 'firewall.pf.state.on' : 'firewall.pf.state.off');
  }

  async function toggle(f: Forward, e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const want = input.checked;
    failure = null;
    if (want) {
      const c = conflict(cfg, zones, { src: f.src, protos: f.protos, ext: f.ext }, f.section);
      if (c) {
        input.checked = false;
        failure = conflictText(c);
        return;
      }
    }
    busy = f.section;
    failure = await stage(toggleOps(f, want), t('firewall.pf.label', { name: f.name }));
    busy = null;
    if (failure) input.checked = f.enabled;
  }
</script>

<div id="port-forwards" class="anchor" tabindex="-1">
  <Card
    title={t('firewall.pf.title')}
    meta={forwards.length ? t('firewall.pf.meta', { on, count: forwards.length }) : undefined}
  >
    {#snippet action()}
      <Button variant="primary" size="sm" icon="plus" onclick={() => (dialog = {})}>
        {t('firewall.pf.add')}
      </Button>
    {/snippet}
    {#if failure}
      <Banner tone="danger" title={t('firewall.pf.toggleFailed')} flat>{failure}</Banner>
    {/if}
    {#each shared as u (u.interface)}
      {const ports = $derived(u.tunnel!.ports!)}
      {const out = $derived(lost(ports))}
      <Banner tone={out.length ? 'warning' : 'info'} flat>
        {t('firewall.pf.shared', {
          name: u.name || t(`internet.uplink.${u.interface}`),
          ports: portRanges(ports),
        })}
        {#if out.length}{t('firewall.pf.sharedOut', { names: out.join(', ') })}{/if}
      </Banner>
    {/each}
    {#if forwards.length}
      <table class="forwards">
        <caption class="sr-only">{t('firewall.pf.caption')}</caption>
        <thead>
          <tr>
            <th scope="col" class="on">{t('firewall.pf.col.on')}</th>
            <th scope="col">{t('firewall.pf.col.name')}</th>
            <th scope="col">{t('firewall.pf.col.proto')}</th>
            <th scope="col">{t('firewall.pf.col.ext')}</th>
            <th scope="col">{t('firewall.pf.col.dest')}</th>
            <th scope="col"><span class="sr-only">{t('firewall.pf.col.actions')}</span></th>
          </tr>
        </thead>
        <tbody>
          {#each forwards as f (f.section)}
            {const d = $derived(deviceOf(f))}
            <tr id="rule-{f.section}" tabindex="-1" class={{ off: !f.enabled }}>
              <td class="on">
                <label class="hit">
                  <Switch
                    checked={f.enabled}
                    aria-label={t('firewall.pf.toggle', { name: f.name })}
                    disabled={busy === f.section}
                    onchange={(e) => toggle(f, e)}
                  />
                </label>
              </td>
              <th scope="row" class="name">
                <strong>{f.name}</strong>
                <span class="muted tiny">{stateLine(f)}</span>
              </th>
              <td class="proto" data-label={t('firewall.pf.col.proto')}>
                <Badge tone="neutral" dot={false}>{protoLabel(f.protos)}</Badge>
              </td>
              <td class="num" data-label={t('firewall.pf.col.ext')}>
                {t('firewall.pf.port', { port: f.ext })}
              </td>
              <td class="dest" data-label={t('firewall.pf.col.dest')}>
                <span class="stack">
                  <span>{d?.name ?? t('firewall.pf.unknownDevice')}</span>
                  <span class="mono muted">{f.destIp}:{f.destPort}</span>
                </span>
              </td>
              <td class="act">
                <Button
                  variant="ghost"
                  size="sm"
                  aria-label={t('firewall.pf.edit', { name: f.name })}
                  onclick={() => (dialog = { forward: f })}
                >
                  {t('firewall.edit')}
                </Button>
              </td>
            </tr>
          {/each}
        </tbody>
      </table>
    {:else}
      <p class="muted small">{t('firewall.pf.none')}</p>
    {/if}
  </Card>
</div>

{#if dialog}
  <ForwardModal {cfg} {zones} {devices} forward={dialog.forward} onclose={() => (dialog = null)} />
{/if}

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
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 19px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
    font-weight: 400;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .num {
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  .forwards {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  .forwards th,
  .forwards td {
    padding: 8px;
    text-align: left;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  .forwards thead th {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
  }
  .forwards tbody tr:last-child > * {
    border-bottom: 0;
  }
  .forwards tbody tr {
    scroll-margin: 80px;
  }
  .forwards tbody tr:focus-visible {
    outline: 2px solid var(--accent);
    outline-offset: -2px;
  }
  th.on,
  td.on {
    width: 64px;
  }
  .hit {
    display: inline-flex;
    align-items: center;
    min-height: var(--touch-target);
    min-width: var(--touch-target);
    cursor: pointer;
  }
  .name {
    font-weight: 400;
  }
  .name strong {
    display: block;
    font-size: 14px;
    overflow-wrap: anywhere;
  }
  tr.off .name strong {
    color: var(--ink-muted);
  }
  .stack {
    display: flex;
    flex-direction: column;
    gap: 2px;
    overflow-wrap: anywhere;
  }
  .act {
    text-align: right;
  }
  @media (max-width: 760px) {
    .forwards thead {
      display: none;
    }
    .forwards tbody tr {
      display: grid;
      grid-template-columns: auto minmax(0, 1fr) auto;
      gap: 6px 12px;
      padding: 12px 0;
      border-bottom: 1px solid var(--border);
    }
    .forwards tbody tr:last-child {
      border-bottom: 0;
    }
    .forwards th,
    .forwards td {
      padding: 0;
      border: 0;
      width: auto;
    }
    td.on {
      grid-column: 1;
      grid-row: 1;
      align-self: center;
    }
    .name {
      grid-column: 2;
      grid-row: 1;
    }
    .act {
      grid-column: 3;
      grid-row: 1;
    }
    .forwards td[data-label] {
      grid-column: 2 / 4;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
    }
    .forwards td[data-label]::before {
      content: attr(data-label);
      color: var(--ink-muted);
      flex-shrink: 0;
    }
    .dest .stack {
      align-items: flex-end;
      text-align: right;
    }
  }
</style>
