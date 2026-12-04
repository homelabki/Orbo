<!--
  @component
  bridge mode (#232): switch a repeater to bridge mode (relayd: wired devices get addresses from the box)
  or back to router mode. Stages `wan.setBridge` into safe apply and applies it at once with a 5 minute
  rollback (the computer needs a new address before it can press Keep), then shows where Orbo went.
-->
<script lang="ts">
  import { backend, type BridgeChange, type WanOverview } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import { BRIDGE_TIMEOUT, bridgeTarget, type BridgeTarget } from '$lib/bridge/bridge';
  import BridgeReconnect from '$lib/bridge/BridgeReconnect.svelte';
  import ModeChoice from '$lib/bridge/ModeChoice.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import { opt, routedLan, type Configs } from './ops';

  interface Props {
    /** true: turn bridge mode on; false: back to router mode. */
    on: boolean;
    cfg: Configs;
    overview: WanOverview;
    onclose: () => void;
  }

  let { on, cfg, overview, onclose }: Props = $props();

  const wwan = $derived(overview.uplinks.find((u) => u.interface === 'wwan'));
  const ssid = $derived(opt(cfg.wireless?.wwan, 'ssid') ?? '');
  const hostname = $derived(
    opt(
      Object.values(cfg.system ?? {}).find((s) => s['.type'] === 'system'),
      'hostname',
    ) ?? 'OpenWrt',
  );
  let failure = $state<string | null>(null);
  let busy = $state(false);
  let target = $state<BridgeTarget | null>(null);
  const missing = $derived(on && features.get('relayd')?.installed === false);
  const routed = $derived(routedLan(cfg)?.address ?? '192.168.1.1');

  async function go() {
    failure = null;
    busy = true;
    const r = await apply.stageVia(
      () => backend.wan.setBridge(on),
      (d: BridgeChange) => d.status,
    );
    if (!r.ok) {
      busy = false;
      const d = describeError(r.error);
      failure = `${d.reason} ${d.fix}`;
      return;
    }
    target = bridgeTarget(r.data, on);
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
  title={t(on ? 'bridge.modal.titleOn' : 'bridge.modal.titleOff')}
  description={target
    ? undefined
    : t(on ? 'bridge.modal.leadOn' : 'bridge.modal.leadOff', { ssid, address: routed })}
  onClose={onclose}
  {busy}
  width={600}
>
  <div class="body">
    {#if target}
      <BridgeReconnect {target} confirming={apply.state === 'confirming' && !apply.foreign} to="/internet" />
    {:else if on}
      <ModeChoice value="bridge" onChange={() => {}} {ssid} choices={false} />
      <p class="muted">
        {t('bridge.where', { address: wwan?.ipv4?.address ?? t('bridge.where.fromBox'), hostname })}
      </p>
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>
  {#snippet footer()}
    {#if target}
      <Button variant="primary" readonlyOk onclick={onclose}>{t('common.done')}</Button>
    {:else}
      <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
      <Button variant="primary" onclick={() => void go()} disabled={busy || missing}>
        {t(on ? 'bridge.modal.goOn' : 'bridge.modal.goOff')}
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
