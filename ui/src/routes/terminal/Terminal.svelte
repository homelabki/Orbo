<!--
  @component
  The terminal itself (#202): opens a session when it mounts, shows ttyd in a full-height iframe, and
  closes the session when it unmounts. Reconnect starts a fresh session (ttyd serves one client,
  once); Open in a new tab moves the session to a tab (to accept the certificate on HTTPS); Close
  stops ttyd. The demo has no router behind it: it shows what would open instead of an iframe.
-->
<script lang="ts">
  import { onDestroy, onMount } from 'svelte';
  import { backend as defaultBackend, type ApiError, type Backend, type TerminalSession } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { features as globalFeatures, type FeatureStore } from '$lib/states/features.svelte';
  import { openError, terminalUrl } from './model';
  import InstallCard from '$lib/states/InstallCard.svelte';

  interface Props {
    api?: Pick<Backend, 'terminal' | 'kind'>;
    /** Embed ttyd; off in the demo, which has no router. */
    live?: boolean;
    /** Window location to build the URL from (tests). */
    loc?: Pick<Location, 'hostname' | 'protocol'>;
    /** #310: the feature list, for Install orbo-ttyd when OpenWrt's ttyd failed. */
    store?: FeatureStore;
  }

  let {
    api = defaultBackend,
    live = api.kind === 'router',
    loc = location,
    store = globalFeatures,
  }: Props = $props();

  type Phase = 'opening' | 'open' | 'tab' | 'closed' | 'failed';
  let phase = $state<Phase>('opening');
  let session = $state.raw<TerminalSession | null>(null);
  let error = $state.raw<ApiError | null>(null);
  /** Bumped by every action, so a late answer of an older one is ignored. */
  let gen = 0;

  const url = $derived(session ? terminalUrl(session, loc) : null);
  const tls = $derived(loc.protocol === 'https:');

  async function open(): Promise<TerminalSession | null> {
    const my = ++gen;
    phase = 'opening';
    error = null;
    session = null;
    const r = await api.terminal.open({ tls, host: loc.hostname });
    if (my !== gen) return null;
    if (!r.ok) {
      error = r.error;
      phase = 'failed';
      return null;
    }
    session = r.data;
    phase = 'open';
    return r.data;
  }

  async function newTab() {
    // Opened now, inside the click, so no popup blocker stops it; pointed at the session once it exists.
    const w = window.open('', '_blank');
    const s = await open();
    if (!s || !w) {
      w?.close();
      return;
    }
    w.opener = null;
    w.location.href = terminalUrl(s, loc);
    phase = 'tab';
  }

  async function close() {
    gen++;
    session = null;
    error = null;
    phase = 'closed';
    await api.terminal.close();
  }

  onMount(() => {
    void open();
  });

  // #310: OpenWrt's ttyd is installed and Orbo's build can be added next to it.
  const own = $derived(!!store.get('terminal')?.own);
  let hadOwn = false;
  $effect(() => {
    // Once orbo-ttyd is installed (the offer goes), a failed terminal starts again on it.
    if (hadOwn && !own && phase === 'failed') void open();
    hadOwn = own;
  });
  onDestroy(() => {
    gen++;
    if (phase !== 'closed') void api.terminal.close();
  });

  const badge = $derived(
    phase === 'open'
      ? { tone: 'success' as const, text: t('terminal.state.open') }
      : phase === 'opening'
        ? { tone: 'info' as const, text: t('terminal.state.opening') }
        : phase === 'tab'
          ? { tone: 'info' as const, text: t('terminal.state.tab') }
          : { tone: 'neutral' as const, text: t('terminal.state.closed') },
  );
</script>

<section class="term" aria-labelledby="terminal-title">
  <div class="bar">
    <h2 id="terminal-title" class="title">{t('terminal.title')}</h2>
    <Badge tone={badge.tone}>{badge.text}</Badge>
    <div class="actions">
      <Button size="sm" icon="refresh" onclick={() => void open()} disabled={phase === 'opening'}>
        {t('terminal.reconnect')}
      </Button>
      {#if live}
        <Button size="sm" icon="external" onclick={() => void newTab()} disabled={phase === 'opening'}>
          {t('terminal.newTab')}
        </Button>
      {/if}
      <Button
        size="sm"
        variant="danger-quiet"
        icon="close"
        onclick={() => void close()}
        disabled={phase === 'closed'}
      >
        {t('terminal.close')}
      </Button>
    </div>
  </div>

  {#if phase === 'failed' && error}
    {@const reason = openError(error)}
    {#if reason}
      <Banner tone="danger" title={t('terminal.error.title')}>
        {reason}
        {#snippet actions()}
          <Button icon="refresh" onclick={() => void open()}>{t('common.retry')}</Button>
        {/snippet}
      </Banner>
    {:else}
      <ErrorBanner {error} what={t('terminal.what')} onRetry={open} />
    {/if}
    {#if own}
      <InstallCard feature="terminal" {store} learnMore={null} />
    {/if}
  {:else if phase === 'closed'}
    <EmptyState title={t('terminal.closedTitle')} body={t('terminal.closedBody')} icon="terminal">
      {#snippet action()}
        <Button variant="primary" icon="terminal" onclick={() => void open()}>{t('terminal.open')}</Button>
      {/snippet}
    </EmptyState>
  {:else if phase === 'tab'}
    <EmptyState title={t('terminal.tabTitle')} body={t('terminal.tabBody')} icon="external" />
  {:else if !live}
    <div class="screen demo" role="img" aria-label={t('terminal.demoTitle')}>
      <pre class="demo-text"><span class="muted">BusyBox v1.37.0 built-in shell (ash)</span>

root@orbo-home:~# <span class="caret" aria-hidden="true"></span></pre>
      <div class="demo-note">
        <strong>{t('terminal.demoTitle')}</strong>
        <span>{t('terminal.demoBody')}</span>
      </div>
    </div>
  {:else if phase === 'open' && url}
    <iframe
      class="screen"
      src={url}
      title={t('terminal.frame')}
      referrerpolicy="no-referrer"
      allow="clipboard-read; clipboard-write"
    ></iframe>
  {:else}
    <div class="screen" aria-busy="true"></div>
  {/if}

  {#if phase !== 'closed' && phase !== 'failed'}
    <p class="hint">
      {t('terminal.hint', { minutes: Math.round((session?.idle_timeout ?? 1800) / 60) })}
      {#if tls && live}{t('terminal.hintTls', { port: session?.port ?? 8890 })}{/if}
    </p>
  {/if}
</section>

<style>
  .term {
    flex: 1;
    display: flex;
    flex-direction: column;
    gap: 12px;
    min-height: 0;
  }
  .bar {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 12px;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .actions {
    margin-left: auto;
    display: flex;
    flex-wrap: wrap;
    gap: var(--space-2);
  }
  .screen {
    flex: 1;
    width: 100%;
    min-height: 420px;
    box-sizing: border-box;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: #0b0f17;
  }
  .demo {
    position: relative;
    display: flex;
    flex-direction: column;
    justify-content: space-between;
    padding: 14px 16px;
    color: #e6e9ef;
  }
  .demo-text {
    margin: 0;
    font-family: var(--font-mono);
    font-size: 13px;
    line-height: 20px;
    white-space: pre-wrap;
  }
  .muted {
    color: #9aa3b2;
  }
  .caret {
    display: inline-block;
    width: 8px;
    height: 16px;
    vertical-align: text-bottom;
    background: #e6e9ef;
  }
  .demo-note {
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding: 12px 14px;
    border-radius: var(--radius-md);
    background: rgba(255, 255, 255, 0.08);
  }
  .hint {
    margin: 0;
    color: var(--ink-muted);
    font-size: 13px;
  }
  @media (max-width: 639px) {
    .actions {
      margin-left: 0;
      width: 100%;
    }
    .screen {
      min-height: 360px;
    }
  }
</style>
