<!--
  @component
  PoE (#402): the power of the picked port, on or off (staged, safe apply), and "Restart the device", which cuts
  it for a few seconds. Both cut only after a question; it is a stronger one on the port of this browser or of the
  main router. The router checks that again and may know better than the list on screen: then ask once more.
-->
<script lang="ts">
  import { backend, type PoePort, type PoeStatus, type PortInfo } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { describeError } from '$lib/states/describe';
  import { toast } from '$lib/toast.svelte';

  interface Props {
    port: PortInfo;
    poe: PoePort;
    /** What the router answers after a restart was asked for; without it, read it again. */
    onChange: (s?: PoeStatus) => void;
  }

  let { port: p, poe, onChange }: Props = $props();

  type Action = 'off' | 'restart';
  const RISKS = ['request-port', 'uplink-port', 'unchecked'];
  /** The question on screen, about the port it was opened for. */
  let ask = $state.raw<{ action: Action; port: PortInfo; risk: string }>();
  let busy = $state(false);

  const open = (action: Action) =>
    (ask = { action, port: p, risk: p.is_request_port ? 'request-port' : p.uplink ? 'uplink-port' : '' });

  async function run(action: Action | 'on', port: PortInfo, risk: string) {
    busy = true;
    const force = risk !== '';
    const r =
      action === 'restart'
        ? await backend.poe.restart(port.device, force)
        : await backend.poe.setPort(port.device, action === 'on', force);
    busy = false;
    if (r.ok) {
      ask = undefined;
      if (action === 'restart') {
        onChange(r.data as PoeStatus);
        toast({ tone: 'success', title: t('lan.poe.started', { label: port.label }) });
      } else {
        await apply.refresh();
        onChange();
      }
      return;
    }
    const why = r.error.kind === 'invalid' ? r.error.fields?.port : undefined;
    if (action !== 'on' && !force && why && RISKS.includes(why)) {
      ask = { action, port, risk: why };
      return;
    }
    ask = undefined;
    onChange();
    toast({
      tone: 'danger',
      title: t('lan.poe.failed', { label: port.label }),
      body:
        r.error.kind === 'conflict'
          ? t(action === 'restart' ? 'lan.poe.already' : 'apply.conflict.stage')
          : describeError(r.error).reason,
    });
  }
</script>

{#if poe.enabled}
  <!-- Nothing takes power from the port: cutting it would restart nothing. -->
  {#if poe.restarting || !['off', 'searching'].includes(poe.state)}
    <Button size="sm" icon="refresh" disabled={busy || poe.restarting} onclick={() => open('restart')}>
      {t('lan.poe.restart')}
    </Button>
  {/if}
  <Button size="sm" icon="power" disabled={busy || poe.restarting} onclick={() => open('off')}>
    {t('lan.poe.off')}
  </Button>
{:else}
  <Button size="sm" icon="bolt" disabled={busy} onclick={() => run('on', p, '')}>{t('lan.poe.on')}</Button>
{/if}

{#if ask}
  {const { action, port, risk } = $derived(ask)}
  <Modal
    open
    title={t(`lan.poe.${action}Title`, { label: port.label })}
    description={t(`lan.poe.${action}Text`, {
      name: port.name && port.carrier ? port.name : t('lan.poe.thing'),
    })}
    icon={risk ? 'alert' : 'power'}
    tone={risk ? 'danger' : undefined}
    {busy}
    onClose={() => (ask = undefined)}
  >
    {#if risk}
      <Banner tone="danger" title={t(`lan.poe.risk.${risk}`)}>
        {t(action === 'off' ? 'lan.poe.riskOff' : 'lan.poe.riskRestart')}
      </Banner>
    {/if}
    {#snippet footer()}
      <Button onclick={() => (ask = undefined)} disabled={busy}>{t('common.cancel')}</Button>
      <Button variant={risk ? 'danger' : 'primary'} disabled={busy} onclick={() => run(action, port, risk)}>
        {risk
          ? t('lan.poe.anyway', { action: t(`lan.poe.${action}Confirm`) })
          : t(`lan.poe.${action}Confirm`)}
      </Button>
    {/snippet}
  </Modal>
{/if}
