<!--
  @component
  One zone's policies: access to the router (`input`) and between its own devices (`forward`). Warns before
  a change that could cut this browser off (blocking router access from the zone it is in) or open the
  router to the internet; Save then reads "Save anyway". Stages one change set in safe apply.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import { POLICIES, policyRisk, type Policy, type Zone } from './model';
  import { policyOps } from './ops';
  import { stage } from './stage';

  interface Props {
    zone: Zone;
    browser: Zone | undefined;
    onclose: () => void;
  }
  let { zone, browser, onclose }: Props = $props();

  let input = $state<string>(untrack(() => zone.input));
  let forward = $state<string>(untrack(() => zone.forward));
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const options = POLICIES.map((p) => ({ value: p, label: t(`firewall.policy.opt.${p}`) }));
  const risk = $derived(policyRisk(zone, input as Policy, browser));
  const ops = $derived(policyOps(zone, { input: input as Policy, forward: forward as Policy }));

  async function save() {
    busy = true;
    failure = await stage(ops, t('firewall.policy.label', { zone: zone.label }));
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal open title={t('firewall.policy.dialog', { zone: zone.label })} onClose={onclose} {busy} width={520}>
  <div class="fields">
    <Select
      label={t('firewall.policy.input')}
      hint={t('firewall.policy.inputHint')}
      {options}
      bind:value={input}
      disabled={busy}
    />
    <Select
      label={t('firewall.policy.forward')}
      hint={t('firewall.policy.forwardHint')}
      {options}
      bind:value={forward}
      disabled={busy}
    />
  </div>
  {#if risk === 'lockout'}
    <Banner tone="danger" flat>{t('firewall.policy.lockout', { zone: zone.label })}</Banner>
  {:else if risk === 'exposed'}
    <Banner tone="warning" flat>{t('firewall.policy.exposed')}</Banner>
  {/if}
  {#if failure}
    <Banner tone="danger" title={t('firewall.saveFailed')} flat>{failure}</Banner>
  {/if}
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant={risk ? 'danger' : 'primary'} onclick={save} disabled={busy || !ops.length}>
      {risk ? t('firewall.policy.saveAnyway') : t('firewall.save')}
    </Button>
  {/snippet}
</Modal>

<style>
  .fields {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
</style>
