<!--
  @component
  Lights (#400): the device's own LEDs on, off at night or always off, and blinking for a minute to find it.
  Renders nothing when the hardware shows no LED Orbo can drive. Goes through `orbo.leds`; the router does the
  work in the background, so the status is asked again until it is done.
-->
<script lang="ts">
  import { backend, type LedsMode, type LedsStatus } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';

  const MODES: LedsMode[] = ['on', 'schedule', 'off'];
  /** The lights follow within seconds; after that, no more asking. */
  const TRIES = 5;

  const status = resource(() => backend.leds.status(), { connection: null });
  const st = $derived(status.data);

  let mode = $state<LedsMode>('on');
  let start = $state('22:00');
  let stop = $state('07:00');
  let busy = $state(false);
  let tries = 0;

  let shown = '';
  $effect(() => {
    if (!st) return;
    const k = `${st.mode} ${st.start} ${st.stop}`;
    if (k === shown) return;
    shown = k;
    ({ mode, start, stop } = st);
  });

  $effect(() => {
    if (!st || (!st.blink && (st.due === st.dark || tries >= TRIES))) return;
    if (!st.blink) tries++;
    const id = setTimeout(
      () => void status.reload(),
      st.blink ? Math.min(3000, st.blink * 1000 + 500) : 2000,
    );
    return () => clearTimeout(id);
  });

  const same = $derived(mode === 'schedule' && start === stop);
  const ready = $derived(mode !== 'schedule' || (!!start && !!stop && !same));
  const dirty = $derived(
    !!st && (st.mode !== mode || (mode === 'schedule' && (st.start !== start || st.stop !== stop))),
  );

  async function run(call: () => ReturnType<typeof backend.leds.status>, done?: string) {
    busy = true;
    const r = await call();
    busy = false;
    if (!r.ok) {
      toast({ tone: 'danger', title: t('maint.leds.failed'), body: describeError(r.error).reason });
      return;
    }
    tries = 0;
    status.data = r.data;
    if (done) toast({ tone: 'success', title: t(done) });
  }

  const now = (s: LedsStatus) =>
    s.blink
      ? t('maint.leds.blinking', { s: s.blink })
      : s.dark
        ? t(s.mode === 'schedule' ? 'maint.leds.offUntil' : 'maint.leds.offNow', { time: s.stop })
        : t('maint.leds.blinkText');
</script>

{#if st?.count}
  <div class="leds" id="lights">
    <Card title={t('maint.leds.title')}>
      <div class="cols">
        <div class="col">
          <Segmented
            label={t('maint.leds.title')}
            options={MODES.map((m) => ({ value: m, label: t(`maint.leds.mode.${m}`) }))}
            bind:value={mode}
            disabled={busy}
          />
          {#if mode === 'schedule'}
            <div class="times">
              <TextField
                type="time"
                label={t('maint.leds.start')}
                bind:value={start}
                disabled={busy}
                required
              />
              <TextField
                type="time"
                label={t('maint.leds.stop')}
                bind:value={stop}
                error={same ? t('maint.leds.same') : undefined}
                disabled={busy}
                required
              />
            </div>
          {/if}
          <p class="muted">{t('maint.leds.hardware')}</p>
          <div>
            <Button
              variant="primary"
              disabled={busy || !dirty || !ready}
              onclick={() => run(() => backend.leds.set({ mode, start, stop }), 'maint.leds.saved')}
            >
              {t('maint.save')}
            </Button>
          </div>
        </div>

        <div class="col">
          <strong>{t('maint.leds.find')}</strong>
          <p class="muted" aria-live={st.blink ? 'off' : 'polite'}>{now(st)}</p>
          <div>
            {#if st.blink}
              <Button disabled={busy} onclick={() => run(() => backend.leds.blink(true))}>
                {t('maint.leds.stopBlink')}
              </Button>
            {:else}
              <Button icon="search" disabled={busy} onclick={() => run(() => backend.leds.blink(false))}>
                {t('maint.leds.blink')}
              </Button>
            {/if}
          </div>
          <p class="muted">{t('maint.leds.which')}</p>
        </div>
      </div>

      {#if st.mode === 'schedule' && !st.clock}
        <Banner tone="warning" flat>{t('maint.leds.clock')}</Banner>
      {/if}
      {#if st.system_off}<Banner tone="info" flat>{t('maint.leds.systemOff')}</Banner>{/if}
      {#if st.lit.length}
        <details>
          <summary>{t('maint.leds.lit', { n: st.lit.length })}</summary>
          <p class="muted names">{st.lit.join(', ')}</p>
        </details>
      {/if}
    </Card>
  </div>
{/if}

<style>
  .leds {
    grid-column: 1 / -1;
    min-width: 0;
  }
  .cols {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 300px), 1fr));
    gap: 20px 32px;
    align-items: start;
  }
  .col {
    display: flex;
    flex-direction: column;
    gap: 12px;
    min-width: 0;
  }
  .times {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
  }
  .muted {
    margin: 0;
    font-size: 13px;
    line-height: 18px;
    color: var(--ink-muted);
  }
  .names {
    font-family: var(--font-mono);
    overflow-wrap: anywhere;
  }
  summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
</style>
