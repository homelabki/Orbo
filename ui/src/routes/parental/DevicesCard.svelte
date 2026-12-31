<!--
  @component
  Devices (#57): pause or resume one device without changing its group (a `device` section). Lists group
  members and paused devices; "Show all devices" adds every other device the router knows.
-->
<script lang="ts">
  import { backend, type ParentalStatus } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { deviceState, type Known, type Model } from './model';
  import { stage } from './stage';

  interface Props {
    model: Model;
    status: ParentalStatus | undefined;
    devices: Map<string, Known>;
  }

  let { model, status, devices }: Props = $props();

  let all = $state(false);
  let busy = $state<string | null>(null);
  let failure = $state<string | null>(null);

  const relevant = $derived([
    ...new Set([...model.groups.flatMap((g) => g.macs), ...model.devices.map((d) => d.mac)]),
  ]);
  const others = $derived([...devices.values()].filter((d) => !relevant.includes(d.mac)));
  const rows = $derived([
    ...relevant.map((m) => devices.get(m) ?? { mac: m, name: m, online: false }),
    ...(all ? others : []),
  ]);

  const groupsOf = (mac: string) =>
    model.groups
      .filter((g) => g.macs.includes(mac))
      .map((g) => g.name)
      .join(', ') || t('parental.devices.noGroup');

  async function act(mac: string, pause: boolean) {
    busy = mac;
    const f = await stage(() => (pause ? backend.parental.pause({ mac }) : backend.parental.resume({ mac })));
    busy = null;
    failure = f?.message ?? null;
    if (!f && apply.state === 'staged') apply.openReview();
  }
</script>

<div id="parental-devices" class="wrap">
  <Card title={t('parental.devices.title')} meta={t('parental.devices.meta')}>
    <table class="table">
      <thead>
        <tr>
          <th scope="col">{t('parental.devices.device')}</th>
          <th scope="col">{t('parental.devices.group')}</th>
          <th scope="col">{t('parental.devices.status')}</th>
          <th scope="col"><span class="sr-only">{t('parental.devices.actions')}</span></th>
        </tr>
      </thead>
      <tbody>
        {#each rows as d (d.mac)}
          {const s = $derived(deviceState(d.mac, status, model, d.online))}
          <tr>
            <th scope="row">
              <span class="who">
                <strong>{d.name}</strong>
                <span class="mono muted">{d.ip ?? d.mac}</span>
              </span>
            </th>
            <td data-label={t('parental.devices.group')}>{groupsOf(d.mac)}</td>
            <td data-label={t('parental.devices.status')}><Badge tone={s.tone}>{s.label}</Badge></td>
            <td class="act">
              {#if s.paused}
                <Button
                  size="sm"
                  icon="power"
                  disabled={busy !== null}
                  aria-label={t('parental.devices.resumeAria', { name: d.name })}
                  onclick={() => act(d.mac, false)}
                >
                  {t('parental.resume')}
                </Button>
              {:else}
                <Button
                  size="sm"
                  icon="pause"
                  disabled={busy !== null}
                  aria-label={t('parental.devices.pauseAria', { name: d.name })}
                  onclick={() => act(d.mac, true)}
                >
                  {t('parental.devices.pause')}
                </Button>
              {/if}
            </td>
          </tr>
        {:else}
          <tr><td colspan="4" class="muted">{t('parental.devices.empty')}</td></tr>
        {/each}
      </tbody>
    </table>
    {#if others.length}
      <div>
        <Button size="sm" variant="ghost" aria-expanded={all} onclick={() => (all = !all)}>
          {all ? t('parental.devices.fewer') : t('parental.devices.all', { count: others.length })}
        </Button>
      </div>
    {/if}
    {#if failure}
      <Banner tone="danger" title={t('parental.saveFailed')} flat>{failure}</Banner>
    {/if}
  </Card>
</div>

<style>
  .wrap {
    display: flex;
    flex-direction: column;
  }
  .wrap > :global(*) {
    flex: 1;
  }
  .table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  .table th,
  .table td {
    padding: 8px;
    text-align: left;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  .table thead th {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
  }
  .table tbody th {
    font-weight: 400;
  }
  .table tbody tr:last-child > * {
    border-bottom: 0;
  }
  .who {
    display: flex;
    flex-direction: column;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .act {
    text-align: right;
  }
  .muted {
    color: var(--ink-muted);
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip: rect(0 0 0 0);
    white-space: nowrap;
  }
  @media (max-width: 640px) {
    .table thead {
      display: none;
    }
    .table tr {
      display: grid;
      grid-template-columns: 1fr auto;
      gap: 6px 12px;
      padding: 10px 0;
      border-bottom: 1px solid var(--border);
    }
    .table tbody tr:last-child {
      border-bottom: 0;
    }
    .table th,
    .table td {
      padding: 0;
      border: 0;
    }
    .table td[data-label] {
      grid-column: 1;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
    }
    .table td[data-label]::before {
      content: attr(data-label);
      color: var(--ink-muted);
    }
    .table .act {
      grid-column: 2;
      grid-row: 1;
    }
  }
</style>
