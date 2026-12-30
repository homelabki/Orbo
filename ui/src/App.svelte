<!--
  Root: the demo banner, then the login screen or the signed-in app (shell + current route).
  Routing, nav and screen registration: src/routes/index.ts and ui/README.md › Screens and routes.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { isDemo, resetDemo } from '$api';
  import { t } from '$i18n';
  import { navigate, route, startRouter } from '$lib/router.svelte';
  import { boot, checkSession, logout, session, shortModel, toLogin } from '$lib/session.svelte';
  import { shell } from '$lib/shell/state.svelte';
  import AppShell from '$lib/shell/AppShell.svelte';
  import DemoBanner from '$lib/shell/DemoBanner.svelte';
  import NotFound from '$lib/shell/NotFound.svelte';
  import SearchHost from '$lib/search/SearchHost.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import ToastRegion from '$lib/components/ToastRegion.svelte';
  import { apply } from '$lib/apply/apply.svelte';
  import { access, family, readOnly } from '$lib/access.svelte'; // accounts (#257), family (#263)
  import ApplyLayer from '$lib/apply/ApplyLayer.svelte';
  import ApplyPill from '$lib/apply/ApplyPill.svelte';
  import ReconnectKeep from '$lib/apply/ReconnectKeep.svelte'; // reconnect token (#237)
  import { tryDemoApply } from '$lib/apply/demo';
  import { load, resolve } from './routes';
  import { redirectIfUnconfigured } from './routes/setup/status';

  const loginScreen = () => import('./routes/login/Login.svelte');
  // family (#263): a family account sees only this (its own chunk), whatever the address.
  const familyView = () => import('./routes/parental/Family.svelte');

  onMount(() => {
    const stop = startRouter();
    void boot();
    const onVisible = () => document.visibilityState === 'visible' && void checkSession();
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      stop();
      document.removeEventListener('visibilitychange', onVisible);
    };
  });

  const resolved = $derived(resolve(route));
  const nav = $derived(resolved.kind === 'page' ? resolved.nav : undefined);
  const title = $derived(
    resolved.kind === 'not-found'
      ? t('route.notFound.title')
      : (shell.title ?? (nav ? t(nav.label) : t('app.name'))),
  );

  let heading: HTMLElement | undefined = $state();
  let first = true;

  // A new route: clear the previous screen's title, check the session (expired → login, same URL), scroll to
  // the top and move focus to the page heading so screen readers announce the new screen.
  $effect.pre(() => {
    void route.path;
    untrack(() => {
      shell.title = null;
      if (first) {
        first = false;
        return;
      }
      void checkSession();
      void tick().then(() => {
        window.scrollTo(0, 0);
        heading?.focus();
      });
    });
  });

  // Safe apply: read the router's state on boot and after each login, poll only while it is applying.
  $effect(() => {
    if (session.phase === 'app' && !family()) return untrack(() => apply.start());
  });

  // First access: an unconfigured router goes to the setup wizard after sign-in (#21).
  $effect(() => {
    if (session.phase === 'app' && !family()) untrack(() => void redirectIfUnconfigured());
  });

  $effect(() => {
    document.title = session.phase === 'app' ? `${title} · ${t('app.name')}` : t('app.name');
  });

  function restartDemo() {
    resetDemo();
    toLogin();
    navigate('/', { replace: true });
  }
</script>

{#if isDemo}
  <DemoBanner
    onRestart={restartDemo}
    onTryApply={session.phase === 'app' && !family() ? () => void tryDemoApply() : undefined}
  />
{/if}

<ReconnectKeep
  onDone={() => {
    if (session.phase === 'app') void apply.refresh();
  }}
/>

{#if session.phase === 'boot'}
  <div class="boot" aria-busy="true">
    <Logo size={40} /><span class="sr-only">{t('common.loading')}</span>
  </div>
{:else if session.phase === 'login' || session.phase === 'code'}
  {#await loginScreen() then { default: Login }}
    <Login reason={session.reason} error={session.error} />
  {/await}
{:else if family()}
  {#await familyView() then { default: Family }}
    <Family onLogout={() => void logout()} />
  {/await}
{:else if resolved.kind === 'screen'}
  {#await load(resolved.load) then { default: Screen }}
    <Screen params={resolved.params} query={route.query} />
  {/await}
{:else}
  <AppShell
    current={nav?.id}
    {title}
    device={shortModel(session.board?.model)}
    onLogout={() => void logout()}
    bind:heading
  >
    {#snippet banner()}
      {#if readOnly()}
        <Banner
          tone="info"
          icon="eye"
          class="readonly"
          title={t('access.readOnly.title', { user: access.username })}
        >
          {t('access.readOnly.body')}
        </Banner>
      {/if}
      <ApplyLayer />
    {/snippet}
    {#snippet status()}
      <ApplyPill />
    {/snippet}
    {#if resolved.kind === 'page'}
      {#key resolved.load}
        {#await load(resolved.load)}
          <Skeleton lines={4} announce />
        {:then { default: Page }}
          <Page params={resolved.params} query={route.query} />
        {:catch}
          <Banner tone="danger" title={t('route.loadFailed.title')}>
            {t('route.loadFailed.body')}
            {#snippet actions()}
              <Button onclick={() => location.reload()} icon="refresh">{t('route.loadFailed.reload')}</Button>
            {/snippet}
          </Banner>
        {/await}
      {/key}
    {:else}
      <NotFound />
    {/if}
  </AppShell>
  <SearchHost />
{/if}

<ToastRegion />

<style>
  .boot {
    display: grid;
    place-items: center;
    min-height: 60dvh;
  }
</style>
