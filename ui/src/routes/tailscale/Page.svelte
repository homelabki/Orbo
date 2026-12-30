<!--
  @component
  Tailscale (#209): install (the packages flow, with a warning when it will not fit on the flash), on/off,
  sign in (a login link, or an auth key), the router's tailnet address and the other devices, and three
  options: share the home network, offer the router as an exit node, use routes other devices share.
  Sign-in and options are Tailscale's own settings (`tailscale login` / `tailscale set`), applied at once;
  the firewall zone for tailscale0 is UCI, staged through safe apply (pending banner, apply with rollback,
  Keep / Revert), so a mistake there cannot lock anyone out.
-->
<script lang="ts">
  import { onDestroy, untrack } from 'svelte';
  import { backend, type ApiError, type TailscaleOptions } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { headline, isAuthKey, mainIp, needsZone, peerSeen, spaceNote } from './model';

  const LEARN = 'https://openwrt.org/docs/guide-user/services/vpn/tailscale/start';
  const EXTROOT = 'https://openwrt.org/docs/guide-user/additional-software/extroot_configuration';

  const status = resource(() => backend.tailscale.status(), { poll: 15_000 });
  const s = $derived(status.data);

  // Before the install: will it fit? (The router refuses an install that does not.)
  const info = $derived(features.get('tailscale'));
  const missing = $derived(info ? !info.installed : false);
  const pkgs = resource(() => backend.packages.status(), { connection: null });
  const space = $derived(spaceNote(info, pkgs.data?.flash));

  // Faster while signing in or out: the login link and the result come back through status.
  const fast = $derived(!!s?.pending || (s?.state === 'needs-login' && !!s.auth_url));
  $effect(() => {
    if (!fast) return;
    const id = setInterval(() => void status.reload(), 2500);
    return () => clearInterval(id);
  });

  // Read again after each safe-apply step (the firewall zone).
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) void status.reload();
      seen = k;
    });
  });

  let now = $state(Date.now());
  const tick = setInterval(() => (now = Date.now()), 30_000);
  onDestroy(() => clearInterval(tick));

  let busy = $state(false);
  /** Bumped after every write: toggles show the router's value again (also after a failure). */
  let revision = $state(0);
  let key = $state('');
  let keyError = $state<string | undefined>();
  let showKey = $state(false);
  let confirmLogout = $state(false);

  function failed(e: ApiError) {
    const d = describeError(e);
    toast({
      tone: 'danger',
      title: t('ts.failed'),
      body: e.kind === 'conflict' || e.kind === 'invalid' ? e.message : d.reason,
    });
  }

  async function run(call: () => ReturnType<typeof backend.tailscale.status>, done?: string) {
    busy = true;
    const r = await call();
    busy = false;
    revision++;
    if (r.ok) {
      status.data = r.data;
      if (done) toast({ tone: 'success', title: done });
    } else {
      failed(r.error);
      void status.reload();
    }
    return r.ok;
  }

  const setEnabled = (on: boolean) =>
    run(() => backend.tailscale.setEnabled(on), t(on ? 'ts.onToast' : 'ts.offToast'));

  const signIn = () => run(() => backend.tailscale.login());

  async function signInWithKey(e: SubmitEvent) {
    e.preventDefault();
    if (!isAuthKey(key)) {
      keyError = t('ts.key.invalid');
      return;
    }
    keyError = undefined;
    if (await run(() => backend.tailscale.login(key.trim()))) {
      key = '';
      showKey = false;
    }
  }

  async function signOut() {
    confirmLogout = false;
    await run(() => backend.tailscale.logout());
  }

  /** Stage (or remove) the firewall zone through safe apply. */
  async function firewall(on: boolean) {
    busy = true;
    const r = await apply.stageVia(() => backend.tailscale.setFirewall(on));
    busy = false;
    revision++;
    if (r.ok) {
      toast({
        tone: 'info',
        title: t(on ? 'ts.fw.staged' : 'ts.fw.removeStaged'),
        body: t('ts.fw.stagedBody'),
      });
      void status.reload();
    } else if (r.error.kind === 'conflict')
      toast({ tone: 'danger', title: t('ts.failed'), body: t('apply.conflict.stage') });
    else failed(r.error);
  }

  async function setOption(k: keyof TailscaleOptions, on: boolean) {
    const zone = on && s ? needsZone(s, k) : false;
    const ok = await run(() => backend.tailscale.setOptions({ [k]: on }));
    if (ok && zone) await firewall(true);
  }

  const OPTIONS: { key: keyof TailscaleOptions; label: string; text: string }[] = [
    { key: 'lan_routes', label: 'ts.opt.lan', text: 'ts.opt.lanText' },
    { key: 'exit_node', label: 'ts.opt.exit', text: 'ts.opt.exitText' },
    { key: 'accept_routes', label: 'ts.opt.accept', text: 'ts.opt.acceptText' },
  ];

  let opts = $state<TailscaleOptions>({ exit_node: false, lan_routes: false, accept_routes: false });
  let on = $state(false);
  $effect(() => {
    void revision;
    on = !!s?.enabled && !!s?.running;
    if (s?.options) opts = { ...s.options };
  });

  const date = (sec: number) =>
    new Date(sec * 1000).toLocaleDateString([], { day: 'numeric', month: 'short', year: 'numeric' });
  const signedIn = $derived(
    s?.state === 'running' || s?.state === 'needs-approval' || (s?.state === 'stopped' && !!s.tailnet),
  );
</script>

<div class="head">
  <h2 class="title">{s?.installed ? headline(s) : t('ts.title')}</h2>
  <p class="lead">{t('ts.lead')}</p>
</div>

{#if missing && space.unavailable}
  <!-- orbo-tailscale is published in Orbo's own feed: say so rather than offer an install that fails. -->
  <Banner tone="info" title={t('ts.feed.title', { pkg: space.pkg })}>
    {t('ts.feed.body', { pkg: space.pkg })}
    {#snippet actions()}
      <Button variant="ghost" href="#/packages">{t('ts.feed.packages')}</Button>
    {/snippet}
  </Banner>
{:else if missing}
  <!-- Before the install: Orbo's slim build, and whether it fits. -->
  {#if space.fits === false}
    <Banner tone="danger" title={t('ts.space.noFitTitle')}>
      {t(info?.variant === 'stock' ? 'ts.space.noFitStock' : 'ts.space.noFitSmall', {
        need: space.need ?? '',
        free: space.free ?? '',
      })}
      {t('ts.space.howTo')}
      {#snippet actions()}
        <Button variant="ghost" href="#/vpn">{t('ts.space.wireguard')}</Button>
        <Button variant="ghost" iconEnd="external" href={EXTROOT} target="_blank">
          {t('ts.space.extroot')}
        </Button>
      {/snippet}
    </Banner>
  {:else if info?.variant === 'stock'}
    <!-- Orbo's slim build is arm64 only (#403) -->
    <Banner tone="info" title={t('ts.space.stockTitle')}>
      {t('ts.space.stock', { need: space.need ?? '28 MB' })}
    </Banner>
  {:else}
    <Banner tone="info" title={t('ts.space.smallTitle')}>
      {space.free
        ? t('ts.space.small', { pkg: space.pkg, need: space.need ?? '', free: space.free })
        : t('ts.space.smallNoFree', { pkg: space.pkg, need: space.need ?? '' })}
      {t('ts.space.smallRam')}
    </Banner>
  {/if}
{/if}

{#if !(missing && space.unavailable)}
  <FeatureGate feature="tailscale" learnMore={LEARN}>
    {#if status.status === 'loading' && !s}
      <LoadingSkeleton shape="grid" count={2} what={t('ts.what')} />
    {:else if !s}
      {#if status.error}
        <ErrorBanner
          error={status.error}
          what={t('ts.what')}
          reassure
          at={status.failedAt}
          retrying={status.refreshing}
          onRetry={status.reload}
        />
      {/if}
    {:else}
      {#if status.error}
        <ErrorBanner
          error={status.error}
          what={t('ts.what')}
          onRetry={status.reload}
          retrying={status.refreshing}
        />
      {/if}

      <div class="grid">
        <div class="wide stack">
          <Card
            title={t('ts.card.title')}
            meta={s.version ? t('ts.card.version', { version: s.version }) : undefined}
          >
            <Toggle
              size="lg"
              label={t('ts.toggle')}
              description={t('ts.toggleText')}
              bind:checked={on}
              disabled={busy}
              onchange={(e) => setEnabled(e.currentTarget.checked)}
            />

            {#if !s.running}
              <EmptyState icon="mesh" title={t('ts.off.title')} body={t('ts.off.body')} />
            {:else if s.state === 'needs-login'}
              <div class="signin" id="ts-signin">
                <h3 class="sub">{t('ts.login.title')}</h3>
                <p class="muted small">{t('ts.login.body')}</p>
                {#if s.error && !s.pending}
                  <Banner tone="danger" flat title={t('ts.login.failed')}>{s.error}</Banner>
                {/if}
                {#if s.auth_url}
                  <div class="row">
                    <Button variant="primary" iconEnd="external" href={s.auth_url} target="_blank">
                      {t('ts.login.open')}
                    </Button>
                    <span class="muted small">{t('ts.login.wait')}</span>
                  </div>
                  <p class="mono small url">{s.auth_url}</p>
                {:else if s.pending === 'login'}
                  <p class="muted small" role="status">{t('ts.login.pending')}</p>
                {:else}
                  <div class="row">
                    <Button variant="primary" icon="user" onclick={signIn} disabled={busy}>
                      {t('ts.login.button')}
                    </Button>
                    <Button variant="ghost" onclick={() => (showKey = !showKey)} aria-expanded={showKey}>
                      {t('ts.key.toggle')}
                    </Button>
                  </div>
                {/if}
                {#if showKey && !s.auth_url && s.pending !== 'login'}
                  <form class="key" onsubmit={signInWithKey} novalidate>
                    <TextField
                      label={t('ts.key.label')}
                      hint={t('ts.key.hint')}
                      type="password"
                      autocomplete="off"
                      mono
                      bind:value={key}
                      error={keyError}
                      maxlength={210}
                    />
                    <Button type="submit" disabled={busy || !key.trim()}>{t('ts.key.submit')}</Button>
                  </form>
                {/if}
              </div>
            {:else if s.state === 'starting' || s.state === 'unknown'}
              <p class="muted small" role="status">{t('ts.starting')}</p>
            {:else}
              {#if s.state === 'needs-approval'}
                <Banner tone="warning" flat title={t('ts.approval.title')}>{t('ts.approval.body')}</Banner>
              {:else if s.state === 'stopped'}
                <Banner tone="info" flat title={t('ts.paused.title')}>
                  {t('ts.paused.body')}
                  {#snippet actions()}
                    <Button size="sm" onclick={signIn} disabled={busy || !!s.pending}>
                      {t('ts.paused.resume')}
                    </Button>
                  {/snippet}
                </Banner>
              {/if}
              <dl class="facts">
                {#if s.tailnet}
                  <div>
                    <dt>{t('ts.fact.tailnet')}</dt>
                    <dd>{s.tailnet}</dd>
                  </div>
                {/if}
                <div>
                  <dt>{t('ts.fact.address')}</dt>
                  <dd class="mono">{mainIp(s.ips) ?? '—'}</dd>
                </div>
                {#if s.dns_name}
                  <div>
                    <dt>{t('ts.fact.name')}</dt>
                    <dd class="mono">{s.dns_name}</dd>
                  </div>
                {/if}
                {#if s.key_expiry}
                  <div>
                    <dt>{t('ts.fact.expiry')}</dt>
                    <dd>{date(s.key_expiry)}</dd>
                  </div>
                {/if}
              </dl>
              {#if s.ips.length}
                <p class="muted small">{t('ts.reach', { ip: mainIp(s.ips) ?? '' })}</p>
              {/if}
            {/if}

            {#if s.running && signedIn}
              <div class="row end">
                <Button
                  variant="danger-quiet"
                  icon="logout"
                  onclick={() => (confirmLogout = true)}
                  disabled={busy || s.pending === 'logout'}
                >
                  {s.pending === 'logout' ? t('ts.logout.pending') : t('ts.logout.button')}
                </Button>
              </div>
            {/if}

            {#each s.health as h (h)}
              <Banner tone="warning" flat icon="alert">{h}</Banner>
            {/each}
          </Card>

          {#if s.running && s.state !== 'needs-login'}
            <Card title={t('ts.peers.title')} meta={t('ts.peers.meta', { n: s.peers.length })}>
              {#if s.peers.length === 0}
                <EmptyState icon="clients" title={t('ts.peers.empty')} body={t('ts.peers.emptyBody')} />
              {:else}
                <ul class="peers" aria-label={t('ts.peers.title')}>
                  {#each s.peers as p (p.id)}
                    <li class="peer">
                      <span class={['dot', p.online && 'on']} aria-hidden="true"></span>
                      <span class="pname">
                        <strong>{p.name}</strong>
                        <span class="muted small">
                          {[p.os, peerSeen(p, now)].filter(Boolean).join(' · ')}
                        </span>
                      </span>
                      <span class="mono small">{mainIp(p.ips) ?? ''}</span>
                      <span class="tags">
                        {#if p.exit_node}<Badge tone="info">{t('ts.peer.exitInUse')}</Badge>
                        {:else if p.exit_node_option}<Badge>{t('ts.peer.exitOffered')}</Badge>{/if}
                        {#each p.routes as r (r)}<Badge>{r}</Badge>{/each}
                      </span>
                    </li>
                  {/each}
                </ul>
              {/if}
            </Card>
          {/if}
        </div>

        <div class="narrow stack">
          <Card title={t('ts.opt.title')}>
            {#if !s.running || !s.options}
              <p class="muted small">{t('ts.opt.off')}</p>
            {:else}
              {#each OPTIONS as o (o.key)}
                <Toggle
                  label={t(o.label)}
                  description={o.key === 'lan_routes' && s.lan_subnets.length
                    ? `${t(o.text)} ${t('ts.opt.lanNets', { nets: s.lan_subnets.join(', ') })}`
                    : t(o.text)}
                  bind:checked={opts[o.key]}
                  disabled={busy || (o.key === 'lan_routes' && !s.lan_subnets.length)}
                  onchange={(e) => setOption(o.key, e.currentTarget.checked)}
                />
                {#if o.key !== 'accept_routes' && s.options[o.key] && s.state === 'running' && !s.approved[o.key]}
                  <p class="note small">{t('ts.opt.approve')}</p>
                {/if}
              {/each}
            {/if}
          </Card>

          <Card title={t('ts.fw.title')}>
            {#if s.firewall === 'custom'}
              <p class="small">{t('ts.fw.custom')}</p>
            {:else if s.firewall === 'orbo'}
              <p class="small"><Badge tone="success" dot>{t('ts.fw.on')}</Badge></p>
              <p class="muted small">{t('ts.fw.onText')}</p>
              <div class="row">
                <Button size="sm" variant="ghost" onclick={() => firewall(false)} disabled={busy}>
                  {t('ts.fw.remove')}
                </Button>
              </div>
            {:else}
              <p class="muted small">{t('ts.fw.offText')}</p>
              <div class="row">
                <Button size="sm" icon="firewall" onclick={() => firewall(true)} disabled={busy}>
                  {t('ts.fw.add')}
                </Button>
              </div>
            {/if}
          </Card>
        </div>
      </div>
    {/if}
  </FeatureGate>
{/if}

<Modal
  open={confirmLogout}
  title={t('ts.logout.confirmTitle')}
  description={t('ts.logout.confirmBody')}
  tone="danger"
  onClose={() => (confirmLogout = false)}
  width={440}
>
  {#snippet footer()}
    <Button onclick={() => (confirmLogout = false)}>{t('common.cancel')}</Button>
    <Button variant="danger" onclick={signOut}>{t('ts.logout.button')}</Button>
  {/snippet}
</Modal>

<style>
  .head {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .lead {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
  }
  @container page (min-width: 1000px) {
    .wide {
      grid-column: span 8;
    }
    .narrow {
      grid-column: span 4;
    }
  }
  .stack {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .signin {
    display: flex;
    flex-direction: column;
    gap: 10px;
    margin-top: 16px;
  }
  .sub {
    margin: 0;
    font-size: 15px;
    font-weight: 600;
  }
  .signin p {
    margin: 0;
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
  }
  .row.end {
    justify-content: flex-end;
    margin-top: 12px;
  }
  .url {
    overflow-wrap: anywhere;
    color: var(--ink-muted);
  }
  .key {
    display: flex;
    flex-direction: column;
    gap: 10px;
    align-items: flex-start;
    max-width: 480px;
  }
  .key :global(.field) {
    align-self: stretch;
  }
  .facts {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(180px, 1fr));
    gap: 12px 20px;
    margin: 16px 0 8px;
  }
  .facts div {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  dt {
    font-size: 12px;
    color: var(--ink-muted);
  }
  dd {
    margin: 0;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .peers {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .peer {
    display: grid;
    grid-template-columns: auto minmax(0, 1fr) auto;
    align-items: center;
    gap: 4px 12px;
    padding: 10px 0;
    border-top: 1px solid var(--border);
  }
  .peer:first-child {
    border-top: 0;
  }
  .pname {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .tags {
    grid-column: 2 / -1;
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .tags:empty {
    display: none;
  }
  .dot {
    width: 8px;
    height: 8px;
    border-radius: 50%;
    background: var(--led-off);
  }
  .dot.on {
    background: var(--success);
  }
  .note {
    margin: -4px 0 8px;
    color: var(--ink-muted);
  }
</style>
