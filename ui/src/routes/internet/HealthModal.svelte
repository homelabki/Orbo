<!--
  @component
  Health checks of dual WAN: which addresses mwan3 pings on every uplink, how often, and after how many
  missed (or answered) replies an uplink is marked down (or up again).
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { build, dualOps, healthErrors, type Configs, type DualSettings, type HealthSettings } from './ops';
  import { fieldError, stage } from './stage';

  interface Props {
    cfg: Configs;
    dual: DualSettings;
    onclose: () => void;
  }

  let { cfg, dual, onclose }: Props = $props();

  // svelte-ignore state_referenced_locally
  const h = dual.health;
  let targets = $state(h.track_ip.join(', '));
  let interval = $state(String(h.interval));
  let down = $state(String(h.down));
  let up = $state(String(h.up));
  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const health: HealthSettings = {
      track_ip: targets.split(/[\s,]+/).filter(Boolean),
      interval: Number(interval),
      down: Number(down),
      up: Number(up),
    };
    errors = healthErrors(health);
    if (Object.keys(errors).length) return;
    busy = true;
    failure = await stage(
      build(cfg, (o) => dualOps(o, { ...dual, health })),
      t('internet.label.health'),
    );
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={t('internet.health.title')}
  description={t('internet.health.lead')}
  onClose={onclose}
  {busy}
  width={480}
>
  <form id="health-form" class="form" onsubmit={save} novalidate>
    <TextField
      label={t('internet.health.targets')}
      bind:value={targets}
      hint={t('internet.health.targetsHint')}
      error={errors.track_ip ? t(`internet.health.error.${errors.track_ip}`) : undefined}
      mono
      spellcheck="false"
    />
    <div class="three">
      <TextField
        label={t('internet.health.interval')}
        bind:value={interval}
        suffix={t('internet.health.seconds')}
        error={fieldError(errors.interval)}
        inputmode="numeric"
      />
      <TextField
        label={t('internet.health.down')}
        bind:value={down}
        error={fieldError(errors.down)}
        inputmode="numeric"
      />
      <TextField
        label={t('internet.health.up')}
        bind:value={up}
        error={fieldError(errors.up)}
        inputmode="numeric"
      />
    </div>
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="health-form" disabled={busy}>{t('internet.stage')}</Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .three {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 12px;
  }
  @media (max-width: 479px) {
    .three {
      grid-template-columns: minmax(0, 1fr);
    }
  }
</style>
