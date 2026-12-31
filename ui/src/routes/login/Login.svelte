<!--
  Sign-in screen (Login board). Shown by App.svelte whenever there is no session; it is not a route, so the
  URL keeps the screen the user wanted and the app opens it after signing in.
  Any rpcd account (#257): root by default, or one from Settings › Accounts (the same sign-in as LuCI). The
  last user name is remembered on this browser. Before a session exists rpcd answers nothing, so the
  router name and model come from the last successful sign-in on this browser (`routerHint()`).
-->
<script lang="ts">
  import { loginTimeout } from '$lib/signout'; // settings (#64): Sign out after
  import { onMount } from 'svelte';
  import { backend, isDemo, type ApiError } from '$api';
  import { t } from '$i18n';
  import { luciUrl } from '$lib/luci';
  import { VERSION } from '$lib/version';
  import { routerHint, session, signedIn, type LoginReason } from '$lib/session.svelte';
  import { storedUser } from '$lib/access.svelte'; // accounts (#257)
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Code from './Code.svelte'; // two-step sign-in (#395)
  import { clearThrottle, delayFor, readThrottle, recordFailure, secondsLeft } from './throttle';

  interface Props {
    reason?: LoginReason;
    /** The boot check failed (router unreachable). */
    error?: ApiError | null;
  }

  let { reason = null, error = null }: Props = $props();

  const FIELD = 'login-password';

  const hint = routerHint();
  const host = location.hostname;
  const plainHttp = location.protocol === 'http:' && !isDemo;
  const httpsUrl = `https://${host.includes(':') ? `[${host}]` : host}:8889/`;
  const [titleBefore, titleAfter] = t('login.titleHost').split('{host}');
  const subtitle = [hint?.model, isDemo ? null : host].filter(Boolean).join(' · ');

  let username = $state(storedUser());
  let password = $state('');
  let show = $state(false);
  let keep = $state(true);
  let busy = $state(false);
  let failure: 'wrong' | 'unreachable' | null = $state(null);
  /** Delay announced with the last wrong password, seconds. */
  let wait = $state(0);
  let left = $state(0);

  $effect.pre(() => {
    // The boot check could not reach the router: say so until the user tries.
    if (error && error.kind !== 'session-expired' && failure === null && !busy) failure = 'unreachable';
  });

  const input = () => document.getElementById(FIELD) as HTMLInputElement | null;

  let timer: ReturnType<typeof setInterval> | undefined;
  function countdown() {
    clearInterval(timer);
    const tick = () => {
      left = secondsLeft(readThrottle());
      if (left === 0) clearInterval(timer);
    };
    tick();
    if (left > 0) timer = setInterval(tick, 250);
  }

  onMount(() => {
    input()?.focus();
    const th = readThrottle();
    if (secondsLeft(th) > 0) {
      failure = 'wrong';
      wait = delayFor(th.fails);
      countdown();
    }
    return () => clearInterval(timer);
  });

  async function submit(e: SubmitEvent) {
    e.preventDefault();
    if (busy || left > 0 || !password) return;
    busy = true;
    const user = username.trim() || 'root';
    const r = await backend.session.login(user, password, { timeout: loginTimeout(keep) });
    busy = false;
    if (r.ok) {
      clearThrottle();
      password = '';
      await signedIn(user);
      return;
    }
    if (r.error.kind === 'permission-denied' || r.error.kind === 'invalid') {
      failure = 'wrong';
      wait = delayFor(recordFailure().fails);
      countdown();
      input()?.select();
    } else {
      failure = 'unreachable';
    }
  }
</script>

<div class="page">
  <main class="card">
    <div class="head">
      <Logo size={40} withName />
      <div class="titles">
        <h1 class="text-title">
          {#if hint}{titleBefore}<span class="host">{hint.hostname}</span>{titleAfter}{:else}{t(
              'login.title',
            )}{/if}
        </h1>
        {#if subtitle}<p class="sub">{subtitle}</p>{/if}
      </div>
    </div>

    {#if session.phase === 'code'}
      <Code />
    {:else}
      <form onsubmit={submit} aria-label={t('login.form')} aria-busy={busy}>
        {#if reason === 'expired' && !failure}
          <Banner tone="warning" title={t('login.expired.title')}>{t('login.expired.body')}</Banner>
        {:else if reason === 'signed-out' && !failure}
          <Banner tone="info">{t('login.signedOut')}</Banner>
        {:else if reason === 'no-access' && !failure}
          <Banner tone="warning" title={t('login.noAccess.title')}>{t('login.noAccess.body')}</Banner>
        {/if}

        <div class="user">
          <TextField
            label={t('login.user')}
            bind:value={username}
            name="username"
            autocomplete="username"
            autocapitalize="off"
            spellcheck="false"
            mono
            icon="user"
            hint={t('login.userHint')}
          />
        </div>
        <TextField
          id={FIELD}
          label={t('login.password')}
          type={show ? 'text' : 'password'}
          name="password"
          autocomplete="current-password"
          autocapitalize="off"
          spellcheck="false"
          bind:value={password}
        >
          {#snippet end()}
            <button
              type="button"
              class="reveal"
              aria-pressed={show}
              aria-controls={FIELD}
              onclick={() => (show = !show)}
            >
              <Icon name={show ? 'eye-off' : 'eye'} size={18} />
              <span class="sr-only">{t('login.showPassword')}</span>
            </button>
          {/snippet}
        </TextField>
        <label class="check">
          <input type="checkbox" bind:checked={keep} />
          {t('login.keep')}
        </label>

        {#if failure === 'wrong'}
          <Banner tone="danger" title={t('login.wrong')}>
            {left > 0 ? t('login.wait', { seconds: wait }) : t('login.wrongBody')}
          </Banner>
        {:else if failure === 'unreachable'}
          <Banner tone="danger" title={t('login.unreachable')}>{t('login.unreachableBody')}</Banner>
        {/if}

        <Button type="submit" variant="primary" size="lg" readonlyOk disabled={busy || left > 0 || !password}>
          {#if busy}{t('login.signingIn')}
          {:else if left > 0}{t('login.submitWait', { seconds: left })}
          {:else}{t('login.submit')}{/if}
        </Button>
      </form>
    {/if}

    <div class="foot">
      <a href={luciUrl()} target="_blank" rel="noopener noreferrer">
        {t('login.luci')}<Icon name="external" size={14} />
        <span class="sr-only">{t('shell.newTab')}</span>
      </a>
      {#if plainHttp}
        <a href={httpsUrl}><Icon name="vpn" size={14} />{t('login.https')}</a>
      {/if}
    </div>
  </main>
  <p class="version">
    {hint
      ? t('login.versionOn', { version: VERSION, release: hint.release })
      : t('login.version', { version: VERSION })}
  </p>
</div>

<style>
  .page {
    min-height: calc(100dvh - var(--demo-h, 0px));
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 24px;
    padding: 48px 16px;
    background: var(--bg);
  }
  .card {
    width: 100%;
    max-width: 420px;
    display: flex;
    flex-direction: column;
    gap: 24px;
    padding: 36px 36px 32px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-xl);
    box-shadow: var(--shadow-1);
  }
  .head {
    display: flex;
    flex-direction: column;
    gap: 18px;
  }
  .titles {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  h1 {
    margin: 0;
    overflow-wrap: anywhere;
  }
  .host {
    font-family: var(--font-mono);
    font-size: 0.95em;
  }
  .sub {
    margin: 0;
    font-size: 14px;
    line-height: 20px;
    color: var(--ink-muted);
  }
  .card :global(form) {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .reveal {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
    width: 32px;
    height: 32px;
    margin-right: -8px;
    border: 0;
    border-radius: var(--radius-sm);
    background: transparent;
    color: var(--ink-muted);
    cursor: pointer;
  }
  .reveal:hover {
    color: var(--ink);
    background: var(--surface-sunken);
  }
  .check {
    display: flex;
    align-items: center;
    gap: 10px;
    min-height: 44px;
    font-size: 14px;
    cursor: pointer;
  }
  .check input {
    width: 18px;
    height: 18px;
    margin: 0;
    accent-color: var(--accent);
  }
  .card :global(form button[type='submit']) {
    width: 100%;
  }
  .foot {
    display: flex;
    justify-content: space-between;
    flex-wrap: wrap;
    gap: 12px;
    padding-top: 16px;
    border-top: 1px solid var(--border);
  }
  .foot a {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    min-height: 32px;
    font-size: 13px;
    font-weight: 500;
    color: var(--accent);
    text-decoration: none;
  }
  .foot a:hover {
    color: var(--accent-hover);
    text-decoration: underline;
  }
  .version {
    margin: 0;
    font-size: 12px;
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
  @media (pointer: coarse) {
    .reveal {
      width: var(--touch-target);
      height: var(--touch-target);
      margin-right: -12px;
    }
    .foot a {
      min-height: var(--touch-target);
    }
  }
  @media (max-width: 479.98px) {
    .card {
      padding: 24px 20px;
    }
  }
</style>
