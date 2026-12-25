<!--
  @component
  Add or edit the hours when a Wi-Fi network is off (#360): the network, the days the off time starts on, off
  from / back on at. Says when it would leave the house without Home Wi-Fi, so without Orbo. Stages a
  `wifi_schedule` section into safe apply.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import type { ParentalDay } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { stage } from '../internet/stage';
  import DayPicker from '../parental/DayPicker.svelte';
  import { DAYS, minutesOf } from '../parental/model';
  import type { Configs, WifiNet } from './model';
  import { cutsHome, deleteOps, scheduleOps, type WifiSchedule } from './schedule';

  interface Props {
    cfg: Configs;
    /** The networks that can have a schedule. */
    nets: WifiNet[];
    /** All the schedules, for the warning. */
    schedules: WifiSchedule[];
    /** Access points off by schedule now. */
    held: string[];
    /** A device is on a LAN port now. */
    cable: boolean;
    /** The network of `schedule`. */
    net?: WifiNet;
    /** Absent: a new schedule. */
    schedule?: WifiSchedule;
    onclose: () => void;
  }

  let { cfg, nets, schedules, held, cable, net, schedule, onclose }: Props = $props();

  const init = untrack(() => schedule);
  let key = $state(untrack(() => (net ?? nets.find((n) => n.network !== 'lan') ?? nets[0])?.key ?? ''));
  let days = $state<ParentalDay[]>([...(init?.days ?? DAYS)]);
  let start = $state(init?.start ?? '23:00');
  let stop = $state(init?.stop ?? '07:00');
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const n = $derived(net ?? nets.find((x) => x.key === key));
  const from = $derived(minutesOf(start));
  const to = $derived(minutesOf(stop));
  const ready = $derived(!!n && days.length > 0 && from !== null && to !== null);
  const cuts = $derived(
    ready &&
      cutsHome(
        nets,
        [
          ...schedules.filter((s) => s.id !== schedule?.id),
          { ifaces: n!.ifaces.map((i) => i.section), enabled: schedule?.enabled ?? true, days, start, stop },
        ],
        held,
      ),
  );

  async function run(ops: () => ReturnType<typeof scheduleOps>, label: string) {
    busy = true;
    failure = await stage(ops(), t(label, { ssid: n!.ssid }));
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={schedule ? t('wifi.schedule.editTitle', { ssid: n?.ssid ?? '' }) : t('wifi.schedule.addTitle')}
  description={t('wifi.schedule.dialogText')}
  onClose={onclose}
  {busy}
  width={520}
>
  <div class="fields">
    {#if !net}
      <Select
        label={t('wifi.schedule.network')}
        options={nets.map((x) => ({ value: x.key, label: x.ssid }))}
        bind:value={key}
        disabled={busy}
      />
    {/if}
    <DayPicker bind:days disabled={busy} />
    <div class="times">
      <TextField type="time" label={t('wifi.schedule.start')} bind:value={start} disabled={busy} required />
      <TextField type="time" label={t('wifi.schedule.stop')} bind:value={stop} disabled={busy} required />
    </div>
    {#if from !== null && to !== null}
      <p class="muted">{t(to <= from ? 'parental.schedule.overnight' : 'parental.schedule.sameDay')}</p>
    {/if}
    {#if cuts}
      <Banner tone={cable ? 'warning' : 'danger'} title={t('wifi.schedule.cuts.title')} flat>
        {t(cable ? 'wifi.schedule.cuts.cable' : 'wifi.schedule.cuts.none')}
      </Banner>
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>

  {#snippet footer()}
    {#if schedule}
      <Button
        variant="danger-quiet"
        disabled={busy}
        onclick={() => run(() => deleteOps(cfg, schedule.id), 'wifi.schedule.label.delete')}
      >
        {t('parental.schedule.delete')}
      </Button>
    {/if}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button
      variant="primary"
      disabled={busy || !ready}
      onclick={() =>
        run(() => scheduleOps(cfg, n!, { days, start, stop }, schedule?.id), 'wifi.schedule.label.save')}
    >
      {schedule ? t('parental.save') : t('parental.schedule.create')}
    </Button>
  {/snippet}
</Modal>

<style>
  .fields {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .times {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 180px), 1fr));
    gap: 12px;
  }
  .muted {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
</style>
