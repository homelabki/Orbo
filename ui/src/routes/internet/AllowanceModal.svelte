<!--
  @component
  The monthly data allowance of one uplink (#363): limit, reset day, usage so far (the operator's figure
  can be typed in) and the cut-off. Saved at once, not part of the pending changes.
-->
<script lang="ts">
  import { backend, type AllowanceInput, type AllowanceStatus, type UplinkAllowance } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { describeError } from '$lib/states/describe';
  import { formOf, inputOf } from './allowance';

  interface Props {
    allowance: UplinkAllowance;
    name: string;
    onclose: () => void;
    onsaved: (s: AllowanceStatus) => void;
  }

  let { allowance, name, onclose, onsaved }: Props = $props();

  // svelte-ignore state_referenced_locally
  const was = formOf(allowance);
  let form = $state({ ...was });
  let errors = $state<{ limit?: boolean; used?: boolean }>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const days = Array.from({ length: 31 }, (_, i) => String(i + 1));
  const short = $derived(Number(form.day) > 28);

  async function send(input: AllowanceInput) {
    busy = true;
    const r = await backend.allowance.set(input);
    busy = false;
    if (r.ok) return onsaved(r.data);
    const d = describeError(r.error);
    failure = `${d.reason} ${d.fix}`;
  }

  function save(e: SubmitEvent) {
    e.preventDefault();
    const r = inputOf(allowance.interface, form, was);
    errors = 'errors' in r ? r.errors : {};
    if ('input' in r) void send(r.input);
  }
</script>

<Modal
  open
  title={t('internet.allowance.dialog', { name })}
  description={t('internet.allowance.lead')}
  onClose={onclose}
  {busy}
  width={480}
>
  <form id="allowance-form" class="form" onsubmit={save} novalidate>
    <TextField
      label={t('internet.allowance.limit')}
      bind:value={form.limit}
      suffix={t('internet.allowance.gb')}
      hint={t('internet.allowance.limitHint')}
      error={errors.limit ? t('internet.allowance.badAmount') : undefined}
      inputmode="decimal"
      autocomplete="off"
    />
    <Select
      label={t('internet.allowance.day')}
      options={days}
      bind:value={form.day}
      hint={t(short ? 'internet.allowance.dayShort' : 'internet.allowance.dayHint')}
    />
    <TextField
      label={t('internet.allowance.sofar')}
      bind:value={form.used}
      suffix={t('internet.allowance.gb')}
      hint={t('internet.allowance.sofarHint')}
      error={errors.used ? t('internet.allowance.badAmount') : undefined}
      inputmode="decimal"
      autocomplete="off"
    />
    <Toggle
      label={t('internet.allowance.cutoff')}
      description={t('internet.allowance.cutoffText')}
      bind:checked={form.cutoff}
    />
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    {#if allowance.enabled}
      <Button
        variant="ghost"
        onclick={() => send({ uplink: allowance.interface, enabled: false })}
        disabled={busy}
      >
        {t('internet.allowance.remove')}
      </Button>
    {/if}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="allowance-form" disabled={busy}>
      {t('internet.allowance.save')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
</style>
