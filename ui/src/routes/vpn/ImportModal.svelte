<!--
  @component
  Import a WireGuard client (`orbo.vpn importClient`): a name and the provider's wg-quick file, picked
  or pasted. The file (with its private key) goes to the router once and is cleared from the form.
-->
<script lang="ts">
  import { backend } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { toast } from '$lib/toast.svelte';
  import { configError } from './format';
  import { write } from './stage';

  interface Props {
    onclose: () => void;
  }

  let { onclose }: Props = $props();

  let name = $state('');
  let config = $state('');
  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);
  const uid = $props.id();
  const PLACEHOLDER = [
    '[Interface]',
    'PrivateKey = …',
    'Address = …',
    '',
    '[Peer]',
    'PublicKey = …',
    'Endpoint = …',
  ].join('\n');

  async function pick(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = '';
    if (!file) return;
    if (file.size > 16384) {
      errors = { config: t('vpn.import.tooLong') };
      return;
    }
    config = await file.text();
    if (!name.trim()) name = file.name.replace(/\.conf$/i, '').slice(0, 64);
    errors = {};
  }

  async function save(e: SubmitEvent) {
    e.preventDefault();
    errors = {};
    failure = null;
    const f: Record<string, string> = {};
    if (!name.trim()) f.name = t('vpn.error.required');
    if (!config.trim()) f.config = t('vpn.error.required');
    if (Object.keys(f).length) {
      errors = f;
      return;
    }
    busy = true;
    const r = await write(
      () => backend.vpn.importClient({ name: name.trim(), config, enabled: false }),
      (d) => d.status,
    );
    busy = false;
    if (r.ok) {
      config = '';
      if (r.data.ignored.length)
        toast({ tone: 'info', title: t('vpn.import.ignored', { keys: r.data.ignored.join(', ') }) });
      return onclose();
    }
    const c = configError({ fields: r.codes });
    errors = { ...(r.fields.name ? { name: r.fields.name } : {}), ...(c ? { config: c } : {}) };
    if (!errors.name && !errors.config) failure = r.message;
  }
</script>

<Modal
  open
  title={t('vpn.import.title')}
  description={t('vpn.import.lead')}
  onClose={onclose}
  {busy}
  width={560}
>
  <form id="vpn-import-form" class="form" onsubmit={save} novalidate>
    <TextField
      label={t('vpn.import.name')}
      placeholder={t('vpn.import.namePh')}
      bind:value={name}
      error={errors.name}
      maxlength={64}
      autocomplete="off"
    />
    <div class="field">
      <label class="label" for="{uid}-config">{t('vpn.import.config')}</label>
      <textarea
        id="{uid}-config"
        bind:value={config}
        rows="9"
        spellcheck="false"
        autocomplete="off"
        placeholder={PLACEHOLDER}
        aria-invalid={errors.config ? 'true' : undefined}
        aria-describedby="{uid}-msg"></textarea>
      {#if errors.config}
        <span id="{uid}-msg" class="error">{errors.config}</span>
      {:else}
        <span id="{uid}-msg" class="hint">{t('vpn.import.hint')}</span>
      {/if}
      <label class="file">
        <input type="file" accept=".conf,text/plain" onchange={pick} disabled={busy} />
        <span>{t('vpn.import.file')}</span>
      </label>
    </div>
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="vpn-import-form" disabled={busy}>
      {t('vpn.import.submit')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .label {
    font-size: 13px;
    font-weight: 600;
  }
  textarea {
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    padding: 10px 12px;
    color: var(--ink);
    background: var(--surface);
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    resize: vertical;
  }
  textarea:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  textarea[aria-invalid='true'] {
    border-color: var(--danger);
  }
  .hint {
    font-size: 12px;
    color: var(--ink-muted);
  }
  .error {
    font-size: 12px;
    color: var(--danger);
  }
  .file {
    align-self: flex-start;
    position: relative;
    display: inline-flex;
    align-items: center;
    min-height: 32px;
    padding: 0 12px;
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    font-size: 13px;
    font-weight: 600;
    cursor: pointer;
  }
  .file:focus-within {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  .file input {
    position: absolute;
    inset: 0;
    opacity: 0;
    cursor: pointer;
  }
  @media (pointer: coarse) {
    .file {
      min-height: var(--touch-target);
    }
  }
</style>
