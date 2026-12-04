<!--
  @component
  mesh (#250): make this router a satellite of another Orbo router (the main router's pairing code, a Wi-Fi
  mesh or cable backhaul) or a router again. Stages `mesh.setSatellite` into safe apply and applies it at
  once with the bridge timeout (5 minutes: the computer needs a new address before it can press Keep),
  then shows where Orbo went.
-->
<script lang="ts">
  import { backend, type MeshSatellitePlan, type SatelliteChange } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import { BRIDGE_TIMEOUT, type BridgeTarget } from '$lib/bridge/bridge';
  import BridgeReconnect from '$lib/bridge/BridgeReconnect.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { isCode, satelliteTarget } from '$lib/mesh/mesh';
  import SatelliteForm from '$lib/mesh/SatelliteForm.svelte';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';

  interface Props {
    /** true: become a satellite; false: back to router mode. */
    on: boolean;
    /** Router mode: the LAN address it gets back. */
    routed?: string;
    onclose: () => void;
  }

  let { on, routed = '192.168.1.1', onclose }: Props = $props();

  let value = $state<MeshSatellitePlan>({ code: '', backhaul: 'wireless' });
  let failure = $state<string | null>(null);
  let codeError = $state<string | undefined>();
  let busy = $state(false);
  let target = $state<BridgeTarget | null>(null);
  const missing = $derived(on && value.backhaul === 'wireless' && features.get('mesh')?.installed === false);

  async function go() {
    failure = null;
    codeError = undefined;
    if (on && !isCode(value.code)) {
      codeError = t(value.code.trim() ? 'mesh.error.code.bad-value' : 'mesh.error.code.required');
      return;
    }
    busy = true;
    const r = await apply.stageVia(
      () =>
        backend.mesh.setSatellite(on, on ? value.code.trim() : undefined, on ? value.backhaul : undefined),
      (d: SatelliteChange) => d.status,
    );
    if (!r.ok) {
      busy = false;
      const f = r.error.fields ?? {};
      if (f.code) codeError = t(`mesh.error.code.${f.code === 'required' ? 'required' : 'bad-value'}`);
      else {
        const d = describeError(r.error);
        failure = f.package
          ? t('mesh.error.package')
          : f.radio
            ? t(`mesh.error.radio.${f.radio}`)
            : `${d.reason} ${d.fix}`;
      }
      return;
    }
    target = satelliteTarget(r.data, on);
    await apply.apply(BRIDGE_TIMEOUT);
    busy = false;
    if (!apply.active) {
      const d = apply.error?.error ? describeError(apply.error.error) : null;
      failure = d ? `${d.reason} ${d.fix}` : t('apply.error.apply');
      target = null;
    }
  }
</script>

<Modal
  open
  title={t(on ? 'mesh.modal.titleOn' : 'mesh.modal.titleOff')}
  description={target ? undefined : t(on ? 'mesh.modal.leadOn' : 'mesh.modal.leadOff', { address: routed })}
  onClose={onclose}
  {busy}
  width={600}
>
  <div class="body">
    {#if target}
      <BridgeReconnect {target} confirming={apply.state === 'confirming' && !apply.foreign} to="/internet" />
    {:else if on}
      <SatelliteForm {value} onChange={(v) => (value = v)} error={codeError} />
    {:else}
      <p class="muted">{t('mesh.modal.offText')}</p>
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>
  {#snippet footer()}
    {#if target}
      <Button variant="primary" onclick={onclose}>{t('common.done')}</Button>
    {:else}
      <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
      <Button variant="primary" onclick={() => void go()} disabled={busy || missing}>
        {t(on ? 'mesh.modal.goOn' : 'mesh.modal.goOff')}
      </Button>
    {/if}
  {/snippet}
</Modal>

<style>
  .body {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
</style>
