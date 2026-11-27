<!--
  @component
  Fleet bulk (#172): one setting (time zone, or the password of a Wi-Fi network matched by name) or
  one firmware image for several other Orbo routers the browser is signed into, router by router
  through each one's own safe apply or sysupgrade (bulk.ts). This router is never changed here.
-->
<script lang="ts">
  import { backend, type FleetRouter } from '$api';
  import { t, type MessageKey } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { formatSize } from '$lib/states/describe';
  import {
    STEP_TONE,
    applyOne,
    keyOk,
    runAll,
    upgradeOne,
    type BulkProgress,
    type BulkSetting,
  } from './bulk';
  import { displayName, type MemberView } from './model';
  import { systemSection } from '../settings/model';

  interface Props {
    routers: FleetRouter[];
    viewOf: (r: FleetRouter) => MemberView;
    sessionOf: (address: string) => string | undefined;
    /** After a run: ask the routers again. */
    onDone: () => void;
  }
  let { routers, viewOf, sessionOf, onDone }: Props = $props();

  let mode = $state<'setting' | 'firmware' | null>(null);
  let picked = $state<string[]>([]);
  let progress = $state<Record<string, BulkProgress>>({});
  let running = $state(false);
  let started = $state(false);

  let what = $state<BulkSetting['kind']>('timezone');
  let zone = $state('UTC');
  let ssid = $state('');
  let key = $state('');
  let zones = $state<{ name: string; tz: string }[]>([]);
  let image = $state<File | null>(null);

  const ready = (r: FleetRouter) => viewOf(r).state === 'signed-in' && !!sessionOf(r.address);
  const anyReady = $derived(routers.some(ready));

  async function open(m: 'setting' | 'firmware') {
    mode = m;
    started = false;
    progress = {};
    image = null;
    picked = routers.filter(ready).map((r) => r.id);
    if (m === 'setting' && !zones.length) {
      const [z, sys] = await Promise.all([backend.wizard.timezones(), backend.uci.get('system')]);
      if (z.ok) zones = z.data;
      // Start from this router's own zone.
      const own = sys.ok ? systemSection({ system: sys.data })?.zonename : undefined;
      if (typeof own === 'string' && own) zone = own;
    }
  }

  const setting = $derived<BulkSetting>(
    what === 'timezone'
      ? { kind: 'timezone', zonename: zone, tz: zones.find((z) => z.name === zone)?.tz }
      : { kind: 'wifi-key', ssid: ssid.trim(), key },
  );
  const keyIssue = $derived(what === 'wifi-key' && key && !keyOk(key) ? t('fleet.bulk.keyBad') : undefined);
  const valid = $derived(
    picked.length > 0 &&
      (mode === 'firmware' ? !!image : what === 'timezone' ? !!zone : !!ssid.trim() && keyOk(key)),
  );

  function toggle(id: string, on: boolean) {
    picked = on ? [...picked, id] : picked.filter((x) => x !== id);
  }

  async function start() {
    const targets = routers.filter((r) => picked.includes(r.id) && ready(r));
    started = running = true;
    const data = mode === 'firmware' && image ? new Uint8Array(await image.arrayBuffer()) : null;
    const s = setting;
    await runAll(
      targets,
      (r, onStep) => {
        const session = sessionOf(r.address) ?? '';
        const m = backend.fleet.member(r.address, session);
        return data
          ? upgradeOne(m, data, () => backend.fleet.overview(r.address, session), onStep)
          : applyOne(m, s, onStep);
      },
      (r, p) => (progress = { ...progress, [r.id]: p }),
    );
    running = false;
    onDone();
  }

  const stepKey = (p: BulkProgress) => `fleet.bulk.step.${p.step}` as MessageKey;
  const close = () => (mode = null);
</script>

<Card title={t('fleet.bulk.title')}>
  <p class="muted small">{t('fleet.bulk.text')}</p>
  {#if !anyReady}<p class="muted small">{t('fleet.bulk.none')}</p>{/if}
  <div class="row">
    <Button icon="settings" disabled={!anyReady} onclick={() => void open('setting')}>
      {t('fleet.bulk.setting')}
    </Button>
    <Button icon="maintenance" disabled={!anyReady} onclick={() => void open('firmware')}>
      {t('fleet.bulk.firmware')}
    </Button>
  </div>
</Card>

<Modal
  open={mode !== null}
  title={t(mode === 'firmware' ? 'fleet.bulk.firmwareTitle' : 'fleet.bulk.settingTitle')}
  onClose={close}
  busy={running}
>
  {#if !started}
    <form
      class="form"
      onsubmit={(e) => {
        e.preventDefault();
        if (valid) void start();
      }}
    >
      {#if mode === 'setting'}
        <Select
          label={t('fleet.bulk.what')}
          options={[
            { value: 'timezone', label: t('fleet.bulk.what.tz') },
            { value: 'wifi-key', label: t('fleet.bulk.what.key') },
          ]}
          bind:value={what}
        />
        {#if what === 'timezone'}
          <Select
            label={t('fleet.bulk.what.tz')}
            options={(zones.length ? zones : [{ name: zone }]).map((z) => z.name)}
            bind:value={zone}
          />
        {:else}
          <TextField
            label={t('fleet.bulk.ssid')}
            hint={t('fleet.bulk.ssidHint')}
            autocomplete="off"
            spellcheck={false}
            bind:value={ssid}
          />
          <TextField
            label={t('fleet.bulk.key')}
            autocomplete="new-password"
            spellcheck={false}
            bind:value={key}
            error={keyIssue}
          />
        {/if}
        <Banner tone="info" flat>{t('fleet.bulk.safe')}</Banner>
      {:else}
        <Banner tone="warning" flat>{t('fleet.bulk.fw.warn')}</Banner>
        <label class="file">
          <span>{t('fleet.bulk.fw.file')}</span>
          <input type="file" onchange={(e) => (image = e.currentTarget.files?.[0] ?? null)} />
        </label>
        {#if image}<p class="muted small">{image.name} · {formatSize(image.size)}</p>{/if}
      {/if}
      <fieldset>
        <legend>{t('fleet.bulk.routers')}</legend>
        {#each routers as r (r.id)}
          {@const ok = ready(r)}
          <label class="check">
            <input
              type="checkbox"
              disabled={!ok}
              checked={ok && picked.includes(r.id)}
              onchange={(e) => toggle(r.id, e.currentTarget.checked)}
            />
            <span>{displayName(r, viewOf(r).overview)}</span>
            {#if !ok}<span class="muted tiny">{t('fleet.bulk.signInFirst')}</span>{/if}
          </label>
        {/each}
      </fieldset>
      <div class="actions">
        <Button variant="ghost" onclick={close}>{t('common.cancel')}</Button>
        <Button variant="primary" type="submit" disabled={!valid}>
          {t(mode === 'firmware' ? 'fleet.bulk.upgrade' : 'fleet.bulk.apply')}
        </Button>
      </div>
    </form>
  {:else}
    <ul class="results">
      {#each routers.filter((r) => progress[r.id]) as r (r.id)}
        {@const p = progress[r.id]!}
        <li>
          <div class="line">
            <strong>{displayName(r, viewOf(r).overview)}</strong>
            <Badge tone={STEP_TONE[p.step]}>{t(stepKey(p))}</Badge>
          </div>
          {#if p.step === 'uploading'}<Meter value={p.pct ?? 0} label={t('fleet.bulk.step.uploading')} />{/if}
          {#if p.detail}<p class="muted small">{p.detail}</p>{/if}
        </li>
      {/each}
    </ul>
    <div class="actions">
      {#if running}
        <p class="muted small">{t('fleet.bulk.running')}</p>
      {:else}
        <Button variant="primary" onclick={close}>{t('common.done')}</Button>
      {/if}
    </div>
  {/if}
</Modal>

<style>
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
  }
  .row,
  .line {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .line {
    justify-content: space-between;
  }
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  fieldset {
    display: flex;
    flex-direction: column;
    gap: 8px;
    margin: 0;
    padding: 0;
    border: 0;
    min-width: 0;
  }
  legend,
  .file span {
    font-size: 13px;
    font-weight: 600;
    margin-bottom: 4px;
  }
  .file {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .check {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
    min-height: 36px;
    font-size: 14px;
  }
  .check input {
    width: 16px;
    height: 16px;
    margin: 0;
    accent-color: var(--accent);
  }
  .results {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .results li {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .actions {
    display: flex;
    justify-content: flex-end;
    align-items: center;
    gap: 8px;
    margin-top: 6px;
  }
</style>
