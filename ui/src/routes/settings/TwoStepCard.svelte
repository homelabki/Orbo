<!--
  @component
  Settings › Two-step sign-in (#395): a code from an authenticator app after the password, for the account
  that is signed in. The router makes the secret and the recovery codes and checks every code; the QR code
  is drawn here from what it sent. It protects Orbo only: LuCI and SSH keep the password alone, and the card
  says so before anything is turned on.
-->
<script lang="ts">
  import { backend } from '$api';
  import { t } from '$i18n';
  import { dayMonth } from '$lib/dates';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import QrCode from '$lib/components/QrCode.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { codeError, sshCommand } from '../login/twostep';

  const st = resource(() => backend.twostep.status());
  const on = $derived(st.data?.on ?? false);

  /** setup: QR code, then a first code; off / renew: a code first; codes: the recovery codes, once. */
  let step = $state<'setup' | 'off' | 'renew' | 'codes' | null>(null);
  let setup = $state<{ secret: string; uri: string } | null>(null);
  let codes = $state<string[]>([]);
  let code = $state('');
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const canCopy = typeof navigator !== 'undefined' && !!navigator.clipboard;
  /** The secret in groups of four, to type by hand. */
  const spaced = $derived(setup?.secret.replace(/(.{4})(?=.)/g, '$1 ') ?? '');

  function open(what: 'setup' | 'off' | 'renew') {
    step = what;
    code = '';
    failure = null;
  }

  function close() {
    step = null;
    setup = null;
    codes = [];
    code = '';
  }

  async function begin() {
    busy = true;
    const r = await backend.twostep.start();
    busy = false;
    if (!r.ok) {
      toast({ tone: 'danger', title: t('twostep.failed'), body: describeError(r.error).reason });
      return;
    }
    setup = r.data;
    open('setup');
  }

  async function submit(e: SubmitEvent) {
    e.preventDefault();
    if (busy || !code.trim()) return;
    busy = true;
    failure = null;
    if (step === 'off') {
      const r = await backend.twostep.disable(code);
      if (r.ok) {
        st.data = r.data;
        close();
        toast({ tone: 'success', title: t('twostep.offDone') });
      } else failure = codeError(r.error);
    } else {
      const r = await (step === 'setup' ? backend.twostep.confirm(code) : backend.twostep.newCodes(code));
      if (r.ok) {
        st.data = r.data.status;
        codes = r.data.codes;
        setup = null;
        step = 'codes';
      } else failure = codeError(r.error);
    }
    busy = false;
  }

  async function copy() {
    try {
      await navigator.clipboard.writeText(codes.join('\n'));
      toast({ tone: 'success', title: t('twostep.codes.copied') });
    } catch {
      /* no permission: the codes can be selected or downloaded */
    }
  }

  function download() {
    const url = URL.createObjectURL(new Blob([codes.join('\n') + '\n'], { type: 'text/plain' }));
    const a = document.createElement('a');
    a.href = url;
    a.download = 'orbo-recovery-codes.txt';
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  const title = $derived(
    step === 'codes'
      ? t('twostep.codes.title')
      : step === 'off'
        ? t('twostep.offTitle')
        : step === 'renew'
          ? t('twostep.renew')
          : t('twostep.setup.title'),
  );
</script>

<Card title={t('twostep.title')}>
  {#if st.error && !st.data}
    <ErrorBanner error={st.error} what={t('twostep.what')} onRetry={st.reload} retrying={st.refreshing} />
  {:else}
    <div class="row">
      <div class="text">
        <span class="name">
          <strong>{t('twostep.label')}</strong>
          {#if on}<Badge tone="success">{t('twostep.on')}</Badge>{/if}
        </span>
        <span class="muted small">
          {#if on && st.data}
            {t('twostep.since', { date: dayMonth(st.data.since) })}
            {t('twostep.codesLeft', { count: st.data.codes_left })}
          {:else if st.data && !st.data.available}
            {t('twostep.unavailable')}
          {:else}
            {t('twostep.text')}
          {/if}
        </span>
      </div>
      {#if on}
        <div class="buttons">
          <Button size="sm" onclick={() => open('renew')}>{t('twostep.renew')}</Button>
          <Button size="sm" variant="danger-quiet" onclick={() => open('off')}>{t('twostep.off')}</Button>
        </div>
      {:else}
        <Button disabled={busy || !st.data?.available} onclick={() => void begin()}>
          {t('twostep.turnOn')}
        </Button>
      {/if}
    </div>
    {#if on && st.data && st.data.codes_left < 3}
      <Banner tone="warning" flat>{t('twostep.fewCodes')}</Banner>
    {/if}
    <p class="note muted small"><Icon name="info" size={16} /><span>{t('twostep.limits')}</span></p>
  {/if}
</Card>

<Modal open={step !== null} {title} onClose={step === 'codes' ? null : close} {busy}>
  {#if step === 'codes'}
    <div class="form">
      <p class="small">{t('twostep.codes.text')}</p>
      <ul class="codes" aria-label={t('twostep.codes.title')}>
        {#each codes as c (c)}<li>{c}</li>{/each}
      </ul>
      <div class="buttons">
        <Button size="sm" icon="arrow-down" onclick={download}>{t('twostep.codes.download')}</Button>
        {#if canCopy}<Button size="sm" onclick={() => void copy()}>{t('twostep.codes.copy')}</Button>{/if}
      </div>
      <div class="actions">
        <Button variant="primary" readonlyOk onclick={close}>{t('twostep.codes.saved')}</Button>
      </div>
    </div>
  {:else if step}
    <form class="form" onsubmit={submit}>
      {#if step === 'setup' && setup}
        <Banner tone="warning" title={t('twostep.setup.limitsTitle')}>{t('twostep.limits')}</Banner>
        <p class="small">{t('twostep.setup.scan')}</p>
        <div class="qr"><QrCode text={setup.uri} label={t('twostep.setup.qr')} size={196} /></div>
        <p class="small">
          {t('twostep.setup.manual')} <code data-testid="twostep-secret">{spaced}</code>
        </p>
      {:else}
        <p class="small">{t(step === 'off' ? 'twostep.offText' : 'twostep.renewText')}</p>
      {/if}
      <TextField
        label={t(step === 'setup' ? 'twostep.code' : 'twostep.anyCode')}
        bind:value={code}
        mono
        autocomplete="one-time-code"
        inputmode={step === 'setup' ? 'numeric' : 'text'}
        autocapitalize="off"
        spellcheck="false"
        maxlength={16}
        error={failure ?? undefined}
      />
      {#if step === 'setup'}
        <p class="muted small">
          {t('twostep.setup.ssh')} <code>{sshCommand(st.data?.username ?? 'root')}</code>
        </p>
      {/if}
      <div class="actions">
        <Button variant="ghost" onclick={close}>{t('settings.cancel')}</Button>
        <Button
          type="submit"
          variant={step === 'off' ? 'danger' : 'primary'}
          readonlyOk
          disabled={busy || !code.trim()}
        >
          {t(step === 'off' ? 'twostep.off' : step === 'renew' ? 'twostep.renewDo' : 'twostep.turnOn')}
        </Button>
      </div>
    </form>
  {/if}
</Modal>

<style>
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
  }
  .text {
    flex: 1 1 220px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .name,
  .buttons {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  p {
    margin: 0;
  }
  .note {
    display: flex;
    gap: 8px;
    align-items: flex-start;
    margin-top: 10px;
  }
  .note :global(svg) {
    flex-shrink: 0;
    margin-top: 1px;
  }
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .qr {
    display: flex;
    justify-content: center;
  }
  code,
  .codes {
    font-family: var(--font-mono);
    overflow-wrap: anywhere;
  }
  .codes {
    list-style: none;
    margin: 0;
    padding: 12px;
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(120px, 1fr));
    gap: 8px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    user-select: all;
  }
  .actions {
    display: flex;
    justify-content: flex-end;
    gap: 8px;
  }
</style>
