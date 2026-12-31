<!--
  @component
  Temporary guest access (#359): how long and what happens at the end, staged into safe apply; then the QR code,
  the time left and End now. The router ends it by itself (`orbo.guestpass`).
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type ApiError, type GuestPassEnd, type GuestPassStatus } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import { describeError } from '$lib/states/describe';
  import { toast } from '$lib/toast.svelte';
  import { when } from '../parental/model';
  import { timeLeft } from './format';
  import type { WifiNet } from './model';
  import Qr from './Qr.svelte';

  interface Props {
    status: GuestPassStatus;
    /** The guest network of the running pass. */
    net?: WifiNet;
    onchange: (s: GuestPassStatus) => void;
    onshare: (net: WifiNet) => void;
  }
  let { status: s, net, onchange, onshare }: Props = $props();

  let duration = $state('4');
  let end = $state<GuestPassEnd>('password');
  let busy = $state(false);
  let asking = $state(false);
  let failure = $state<string | null>(null);
  let now = $state(Date.now() / 1000);

  $effect(() => {
    void s;
    untrack(() => (now = Date.now() / 1000));
  });

  const durations = $derived([
    ...[2, 4, 8].map((n) => ({ value: `${n}`, label: t('wifi.pass.hours', { n }) })),
    { value: '24', label: t('wifi.pass.day') },
    { value: 'weekend', label: t('wifi.pass.weekend'), disabled: !s.clock },
  ]);

  function explain(e: ApiError): string {
    if (e.kind === 'conflict') return t('apply.conflict.stage');
    const f = e.fields ?? {};
    if (f.duration === 'clock') return t('wifi.pass.noClock');
    if (f.role) return t('wifi.pass.why.follower');
    if (f.guest) return t(`wifi.pass.why.${f.guest === 'not-found' ? 'no-guest' : 'unsupported'}`);
    const d = describeError(e);
    return `${d.reason} ${d.fix}`;
  }

  async function create(e: SubmitEvent) {
    e.preventDefault();
    failure = null;
    busy = true;
    const r = await backend.guestPass.start(
      duration === 'weekend' ? { weekend: true, end } : { hours: Number(duration), end },
    );
    await apply.refresh();
    busy = false;
    if (!r.ok) failure = explain(r.error);
    else toast({ tone: 'info', title: t('wifi.pass.staged.title'), body: t('wifi.pass.staged.body') });
  }

  async function endNow() {
    failure = null;
    busy = true;
    const r = await backend.guestPass.end();
    busy = false;
    asking = false;
    if (r.ok) onchange(r.data);
    else failure = explain(r.error);
  }
</script>

<Card title={t('wifi.pass.title')}>
  <div class="body">
    {#if s.pass}
      {const p = $derived(s.pass)}
      <div class="pass">
        {#if p.state === 'active' && net}
          <Qr
            ssid={net.ssid}
            encryption={net.encryption}
            password={net.key_}
            hidden={net.hidden}
            label={t('wifi.net.qr', { ssid: net.ssid })}
            size={160}
          />
        {/if}
        <div class="facts">
          <div class="line">
            <Badge tone={p.state === 'active' ? 'success' : 'info'}>{t(`wifi.pass.${p.state}`)}</Badge>
            {#if p.state === 'active'}<strong class="left">{timeLeft(p.left)}</strong>{/if}
          </div>
          {#if p.state === 'active'}
            <p>{t(`wifi.pass.until.${p.end}`, { when: when(now + p.left, now) })}</p>
            <p class="muted">{t('wifi.pass.scan', { ssid: p.ssid })}</p>
            <div class="line">
              {#if net}
                {const n = $derived(net)}
                <Button icon="qr" onclick={() => onshare(n)}>{t('wifi.pass.share')}</Button>
              {/if}
              <Button variant="danger-quiet" disabled={busy} onclick={() => (asking = true)}>
                {t('wifi.pass.endNow')}
              </Button>
            </div>
          {:else}
            <p role="status">{t(p.wait ? `wifi.pass.wait.${p.wait}` : 'wifi.pass.endingText')}</p>
          {/if}
        </div>
      </div>
    {:else}
      <p class="muted">{t('wifi.pass.lead')}</p>
      {#if s.ready}
        <form onsubmit={create}>
          <div class="fields">
            <Select
              label={t('wifi.pass.duration')}
              options={durations}
              bind:value={duration}
              hint={s.clock ? undefined : t('wifi.pass.noClock')}
            />
            <Select
              label={t('wifi.pass.end')}
              options={(['password', 'off'] as const).map((v) => ({
                value: v,
                label: t(`wifi.pass.end.${v}`),
              }))}
              bind:value={end}
            />
          </div>
          <p class="muted small">{t('wifi.pass.replaces')}</p>
          <div>
            <Button variant="primary" type="submit" icon="qr" disabled={busy}>
              {t('wifi.pass.create')}
            </Button>
          </div>
        </form>
      {:else}
        <p>{t(`wifi.pass.why.${s.reason ?? 'no-guest'}`)}</p>
      {/if}
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>
</Card>

{#if asking && s.pass}
  <Modal
    open
    icon="alert"
    title={t('wifi.pass.confirm.title')}
    description={t(`wifi.pass.confirm.${s.pass.end}`)}
    {busy}
    onClose={() => (asking = false)}
  >
    {#snippet footer()}
      <Button onclick={() => (asking = false)}>{t('wifi.pass.confirm.cancel')}</Button>
      <Button variant="danger" disabled={busy} onclick={endNow}>{t('wifi.pass.endNow')}</Button>
    {/snippet}
  </Modal>
{/if}

<style>
  .body,
  form,
  .facts {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .facts {
    flex: 1 1 240px;
    min-width: 0;
  }
  .pass {
    display: flex;
    flex-wrap: wrap;
    gap: 16px 20px;
  }
  .line {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 10px;
  }
  .left {
    font-size: 18px;
    font-variant-numeric: tabular-nums;
  }
  .fields {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 220px), 1fr));
    gap: 12px;
  }
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
</style>
