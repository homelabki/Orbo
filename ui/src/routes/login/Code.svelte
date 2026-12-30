<!--
  @component
  The second step of the sign-in (#395), in the Login card once the password was right: the 6 digits of the
  authenticator app, or a recovery code. The router checks it (`orbo.twostep verify`); until then rpcd
  refuses this session everything else, so there is nothing here to get around.
-->
<script lang="ts">
  import { onMount } from 'svelte';
  import { backend } from '$api';
  import { t } from '$i18n';
  import { access } from '$lib/access.svelte';
  import { logout, signedIn } from '$lib/session.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { codeError, sshCommand } from './twostep';

  const FIELD = 'login-code';

  let code = $state('');
  let recovery = $state(false);
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const input = () => document.getElementById(FIELD) as HTMLInputElement | null;
  onMount(() => input()?.focus());

  function swap() {
    recovery = !recovery;
    code = '';
    failure = null;
    input()?.focus();
  }

  async function submit(e: SubmitEvent) {
    e.preventDefault();
    if (busy || !code.trim()) return;
    busy = true;
    const r = await backend.twostep.verify(code);
    if (r.ok) {
      await signedIn(access.username);
      return;
    }
    busy = false;
    failure = codeError(r.error);
    input()?.select();
  }
</script>

<form onsubmit={submit} aria-label={t('twostep.login.form')} aria-busy={busy}>
  <p class="text">{t(recovery ? 'twostep.login.recoveryText' : 'twostep.login.text')}</p>
  <TextField
    id={FIELD}
    label={t(recovery ? 'twostep.recoveryCode' : 'twostep.code')}
    bind:value={code}
    mono
    name="code"
    autocomplete="one-time-code"
    inputmode={recovery ? 'text' : 'numeric'}
    autocapitalize="off"
    spellcheck="false"
    maxlength={16}
  />
  {#if failure}<Banner tone="danger" title={t('twostep.login.refused')}>{failure}</Banner>{/if}
  <Button type="submit" variant="primary" size="lg" readonlyOk disabled={busy || !code.trim()}>
    {t(busy ? 'login.signingIn' : 'login.submit')}
  </Button>
  <div class="links">
    <Button variant="ghost" size="sm" onclick={swap}>
      {t(recovery ? 'twostep.login.useApp' : 'twostep.login.useRecovery')}
    </Button>
    <Button variant="ghost" size="sm" onclick={() => void logout()}>{t('twostep.login.other')}</Button>
  </div>
  {#if recovery}
    <p class="text small">
      {t('twostep.login.lost')} <code>{sshCommand(access.username)}</code>
    </p>
  {/if}
</form>

<style>
  .text {
    margin: 0;
    font-size: 14px;
    line-height: 20px;
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  code {
    font-family: var(--font-mono);
    color: var(--ink);
    overflow-wrap: anywhere;
  }
  .links {
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    gap: 8px;
  }
</style>
