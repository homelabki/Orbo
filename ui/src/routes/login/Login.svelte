<!--
  Sign-in screen, shown by App.svelte whenever there is no session (not a route: the URL keeps the screen the
  user wants, and the app opens it after signing in). The full Login board is #11.
-->
<script lang="ts">
  import { backend, type ApiError } from '$api';
  import { t } from '$i18n';
  import { signedIn, type LoginReason } from '$lib/session.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import TextField from '$lib/components/TextField.svelte';

  interface Props {
    reason?: LoginReason;
    error?: ApiError | null;
  }

  let { reason = null, error = null }: Props = $props();

  let password = $state('');
  let busy = $state(false);
  let failure: ApiError | null = $state(null);
  const shownError = $derived(failure ?? error);

  async function submit(e: SubmitEvent) {
    e.preventDefault();
    if (busy || !password) return;
    busy = true;
    const r = await backend.session.login('root', password);
    busy = false;
    if (r.ok) {
      password = '';
      await signedIn();
    } else {
      failure = r.error;
    }
  }
</script>

<div class="page">
  <main class="card">
    <Logo size={40} withName />
    <h1 class="text-title">{t('login.title')}</h1>
    <form onsubmit={submit} aria-label={t('login.title')}>
      {#if reason === 'expired' && !failure}
        <Banner tone="warning" title={t('login.expired.title')}>{t('login.expired.body')}</Banner>
      {:else if reason === 'signed-out' && !failure}
        <Banner tone="info">{t('login.signedOut')}</Banner>
      {/if}
      <TextField
        label={t('login.password')}
        type="password"
        name="password"
        autocomplete="current-password"
        bind:value={password}
        required
      />
      {#if shownError}
        <Banner
          tone="danger"
          title={t(shownError.kind === 'permission-denied' ? 'login.wrong' : 'login.unreachable')}
        />
      {/if}
      <Button type="submit" variant="primary" size="lg" disabled={busy || !password}>
        {busy ? t('login.signingIn') : t('login.submit')}
      </Button>
    </form>
  </main>
</div>

<style>
  .page {
    min-height: calc(100dvh - var(--demo-h, 0px));
    display: flex;
    align-items: center;
    justify-content: center;
    padding: 48px 16px;
    background: var(--bg);
  }
  .card {
    width: 100%;
    max-width: 420px;
    display: flex;
    flex-direction: column;
    gap: 20px;
    padding: 36px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-xl);
    box-shadow: var(--shadow-1);
  }
  h1 {
    margin: 0;
  }
  form {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
</style>
