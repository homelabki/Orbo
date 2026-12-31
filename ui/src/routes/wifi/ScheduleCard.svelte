<!--
  @component
  Wi-Fi schedules (#360): per network, the hours and days when it is off, whether it is off by schedule now,
  and "On until tomorrow". The schedules are staged into safe apply; the override acts at once, on the router.
-->
<script lang="ts">
  import { backend, type WifiScheduleState, type WifiScheduleStatus } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Switch from '$lib/components/Switch.svelte';
  import { describeError } from '$lib/states/describe';
  import { stage } from '../internet/stage';
  import { scheduleWhen, when } from '../parental/model';
  import type { Configs, WifiNet } from './model';
  import { covers, cutsHome, enableOps, readSchedules, type WifiSchedule } from './schedule';
  import ScheduleModal from './ScheduleModal.svelte';

  interface Props {
    cfg: Configs;
    nets: WifiNet[];
    status: WifiScheduleStatus;
    /** A device is on a LAN port now. */
    cable: boolean;
    onchange: (s: WifiScheduleStatus) => void;
  }
  let { cfg, nets, status, cable, onchange }: Props = $props();

  let editing = $state<{ net?: WifiNet; schedule?: WifiSchedule } | null>(null);
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const schedules = $derived(readSchedules(cfg));
  const stateOf = (n: WifiNet) =>
    status.networks.find((x) => n.ifaces.some((i) => x.ifaces.includes(i.section)));
  const rows = $derived(
    nets
      .map((n) => ({ n, state: stateOf(n), list: schedules.filter((s) => covers(s, n)) }))
      .filter((r) => r.list.length),
  );
  const held = $derived(status.networks.filter((x) => x.off).flatMap((x) => x.ifaces));
  const cuts = $derived(cutsHome(nets, schedules, held));

  const at = (ts: number) => when(ts, status.now, status.zonename);

  function text(s: WifiScheduleState, n: WifiNet): string {
    if (s.pass) return t('wifi.schedule.state.pass');
    if (!n.enabled && !s.off) return ''; // off by hand: not the schedule's business
    if (s.backhaul) return t('wifi.schedule.state.backhaul');
    if (s.skipped) return t('wifi.schedule.state.skipped', { when: at(s.skipped) });
    if (s.off)
      return s.end ? t('wifi.schedule.state.off', { when: at(s.end) }) : t('wifi.schedule.state.offAlways');
    return s.next ? t('wifi.schedule.state.next', { when: at(s.next) }) : '';
  }

  async function toggle(n: WifiNet, s: WifiSchedule, on: boolean) {
    busy = true;
    failure = await stage(enableOps(cfg, s.id, on), t('wifi.schedule.label.save', { ssid: n.ssid }));
    busy = false;
  }

  async function override(s: WifiScheduleState, on: boolean) {
    busy = true;
    const r = await backend.wifiSchedule.override(s.ifaces[0]!, on);
    busy = false;
    failure = null;
    if (r.ok) onchange(r.data);
    else {
      const d = describeError(r.error);
      failure = `${d.reason} ${d.fix}`;
    }
  }
</script>

{#snippet add()}
  <Button size="sm" icon="plus" disabled={!nets.length} onclick={() => (editing = {})}>
    {t('parental.schedule.add')}
  </Button>
{/snippet}

<Card title={t('wifi.schedule.title')} action={status.follower ? undefined : add}>
  <div class="stack">
    {#if status.follower}
      <p class="muted">{t('wifi.schedule.follower')}</p>
    {:else}
      {#if !rows.length}
        <p class="muted">{t('wifi.schedule.empty')}</p>
      {:else if !status.clock}
        <Banner tone="info" flat>{t('wifi.schedule.clock')}</Banner>
      {:else if status.failed}
        <Banner tone="warning" flat>{t('wifi.schedule.failed')}</Banner>
      {/if}
      {#each rows as { n, state: s, list } (n.key)}
        <section aria-label={n.ssid}>
          <div class="net">
            <div class="text">
              <strong>{n.ssid}</strong>
              {#if s}<span class="muted">{text(s, n)}</span>{/if}
            </div>
            {#if s?.busy}
              <Button size="sm" disabled>{t('wifi.schedule.busy')}</Button>
            {:else if s?.skipped && !s.pass}
              <Button size="sm" disabled={busy} onclick={() => override(s, false)}>
                {t('wifi.schedule.resume')}
              </Button>
            {:else if s?.skip && !s.backhaul && !s.pass && (s.off || n.enabled)}
              <Button
                size="sm"
                disabled={busy}
                aria-label={t('wifi.schedule.skipAria', { ssid: n.ssid })}
                onclick={() => override(s, true)}
              >
                {t('wifi.schedule.skip')}
              </Button>
            {/if}
          </div>
          <ul>
            {#each list as x (x.id)}
              {const label = $derived(scheduleWhen(x))}
              <li>
                <span class="hours">{label}</span>
                {#key `${x.enabled}:${busy}`}
                  <Switch
                    checked={x.enabled}
                    disabled={busy}
                    aria-label={t('wifi.schedule.onAria', { ssid: n.ssid, when: label })}
                    onchange={(e: Event) => toggle(n, x, (e.currentTarget as HTMLInputElement).checked)}
                  />
                {/key}
                <Button
                  size="sm"
                  variant="ghost"
                  aria-label={t('wifi.schedule.editAria', { ssid: n.ssid, when: label })}
                  onclick={() => (editing = { net: n, schedule: x })}
                >
                  {t('wifi.edit')}
                </Button>
              </li>
            {/each}
          </ul>
        </section>
      {/each}
      {#if cuts}
        <Banner tone={cable ? 'warning' : 'danger'} title={t('wifi.schedule.cuts.title')} flat>
          {t(cable ? 'wifi.schedule.cuts.cable' : 'wifi.schedule.cuts.none')}
        </Banner>
      {/if}
      {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
    {/if}
  </div>
</Card>

{#if editing}
  <ScheduleModal {cfg} {nets} {schedules} {held} {cable} {...editing} onclose={() => (editing = null)} />
{/if}

<style>
  .stack,
  section {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  section {
    gap: 6px;
  }
  .net,
  li {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 12px;
  }
  .text {
    display: flex;
    flex-direction: column;
    flex: 1 1 180px;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  li {
    padding: 6px 0;
    border-top: 1px solid var(--border);
  }
  .hours {
    flex: 1 1 140px;
    font-variant-numeric: tabular-nums;
  }
  .muted {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
</style>
