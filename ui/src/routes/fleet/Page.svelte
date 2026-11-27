<!--
  @component
  Routers (#79): this router first, then the other Orbo routers the user added by address. The browser
  signs into each one through that router's own /ubus (its own session, kept in this tab only; the
  password is never stored) and shows its name, model, version, uptime, memory, devices online,
  internet and when it last answered, refreshed every 30 s while the screen is visible, with a link to
  its own Orbo. Below, the switch that lets another Orbo router show this one (orbo.main.fleet_cors,
  staged through safe apply).
-->
<script lang="ts">
  import { onMount, untrack } from 'svelte';
  import { backend, type ApiError, type FleetOverview, type FleetRouter } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { describeError } from '$lib/states/describe';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { duration } from '../dashboard/model';
  import Bulk from './Bulk.svelte'; // fleet bulk (#172)
  import {
    BADGE,
    REFRESH_MS,
    addressError,
    ago,
    classify,
    displayName,
    fieldError,
    loadStore,
    memoryPct,
    openUrl,
    saveStore,
    selfOverview,
    sessionLost,
    shareOn,
    shareOps,
    unreachableState,
    type MemberView,
  } from './model';

  const protocol = typeof location === 'undefined' ? 'http:' : location.protocol;

  const list = resource(() => backend.fleet.list());
  const board = resource(() => backend.system.board(), { connection: null });
  const info = resource(() => backend.system.info(), { poll: REFRESH_MS, connection: null });
  const clients = resource(() => backend.clients.list(), { poll: REFRESH_MS, connection: null });
  const wan = resource(() => backend.wan.status(), { poll: REFRESH_MS, connection: null });
  const orbo = resource(() => backend.uci.get('orbo'), { connection: null });

  const self = $derived(
    board.data && info.data ? selfOverview(board.data, info.data, clients.data, wan.data) : null,
  );
  const routers = $derived(list.data ?? []);

  /* ── the other routers ───────────────────────────────────────────── */

  let views = $state<Record<string, MemberView>>({});
  let now = $state(Date.now());
  let store = loadStore();

  function remember(address: string, patch: { session?: string | null; seen?: number }) {
    const e = { ...(store[address] ?? {}) };
    if (patch.session === null) delete e.session;
    else if (patch.session) e.session = patch.session;
    if (patch.seen) e.seen = patch.seen;
    store = { ...store, [address]: e };
    saveStore(store);
  }

  async function check(r: FleetRouter) {
    const session = store[r.address]?.session ?? '';
    const res = await backend.fleet.overview(r.address, session);
    const prev =
      views[r.id] ??
      (store[r.address]?.seen ? { state: 'checking' as const, seen: store[r.address]!.seen } : undefined);
    const v = classify(res, protocol, Date.now(), prev);
    if (session && sessionLost(res)) remember(r.address, { session: null });
    if (v.seen) remember(r.address, { seen: v.seen });
    views = { ...views, [r.id]: v };
  }

  async function refresh() {
    now = Date.now();
    await Promise.all(routers.map(check));
  }

  // A new list (added, removed) asks the routers again.
  $effect(() => {
    const ids = routers.map((r) => `${r.id}@${r.address}`).join(',');
    untrack(() => {
      if (ids) void refresh();
    });
  });

  onMount(() => {
    const timer = setInterval(() => {
      if (document.visibilityState === 'visible') void refresh();
    }, REFRESH_MS);
    const onVisible = () => {
      if (document.visibilityState === 'visible') void refresh();
    };
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      clearInterval(timer);
      document.removeEventListener('visibilitychange', onVisible);
    };
  });

  const viewOf = (r: FleetRouter): MemberView =>
    views[r.id] ?? { state: 'checking', seen: store[r.address]?.seen };

  /* ── add ─────────────────────────────────────────────────────────── */

  let addOpen = $state(false);
  let addAddress = $state('');
  let addName = $state('');
  let addBusy = $state(false);
  let addFailure = $state<string | null>(null);
  let addTouched = $state(false);
  const addIssue = $derived(addTouched ? addressError(addAddress, routers) : null);

  function openAdd() {
    addAddress = '';
    addName = '';
    addFailure = null;
    addTouched = false;
    addOpen = true;
  }

  async function submitAdd() {
    addTouched = true;
    if (addressError(addAddress, routers)) return;
    addBusy = true;
    const r = await backend.fleet.add({
      address: addAddress,
      ...(addName.trim() ? { name: addName.trim() } : {}),
    });
    addBusy = false;
    if (!r.ok) {
      addFailure = fieldError(r.error);
      return;
    }
    addOpen = false;
    toast({ tone: 'success', title: t('fleet.add.done', { name: displayName(r.data) }) });
    await list.reload();
  }

  /* ── rename ──────────────────────────────────────────────────────── */

  let renaming = $state<FleetRouter | null>(null);
  let renameValue = $state('');
  let renameBusy = $state(false);
  let renameFailure = $state<string | null>(null);

  function openRename(r: FleetRouter) {
    renaming = r;
    renameValue = r.name;
    renameFailure = null;
  }

  async function submitRename() {
    if (!renaming) return;
    renameBusy = true;
    const r = await backend.fleet.rename(renaming.id, renameValue.trim());
    renameBusy = false;
    if (!r.ok) {
      renameFailure = fieldError(r.error);
      return;
    }
    renaming = null;
    await list.reload();
  }

  /* ── remove ──────────────────────────────────────────────────────── */

  let removing = $state<FleetRouter | null>(null);
  let removeBusy = $state(false);
  let removeFailure = $state<string | null>(null);

  async function submitRemove() {
    if (!removing) return;
    const target = removing;
    removeBusy = true;
    const r = await backend.fleet.remove(target.id);
    removeBusy = false;
    if (!r.ok) {
      const d = describeError(r.error);
      removeFailure = `${d.reason} ${d.fix}`;
      return;
    }
    const session = store[target.address]?.session;
    if (session) void backend.fleet.logout(target.address, session);
    const { [target.address]: _gone, ...rest } = store;
    store = rest;
    saveStore(store);
    removing = null;
    toast({ tone: 'success', title: t('fleet.remove.done', { name: displayName(target) }) });
    await list.reload();
  }

  /* ── sign in / out ───────────────────────────────────────────────── */

  let signing = $state<FleetRouter | null>(null);
  let password = $state('');
  let signBusy = $state(false);
  let signFailure = $state<string | null>(null);

  function openSignIn(r: FleetRouter) {
    signing = r;
    password = '';
    signFailure = null;
  }

  function signInError(e: ApiError): string {
    if (e.kind === 'permission-denied') return t('fleet.signin.wrong');
    if (e.kind === 'network' || e.kind === 'timeout')
      return t(
        unreachableState(protocol) === 'certificate'
          ? 'fleet.signin.certificate'
          : 'fleet.signin.unreachable',
      );
    const d = describeError(e);
    return `${d.reason} ${d.fix}`;
  }

  async function submitSignIn() {
    if (!signing || !password) return;
    const target = signing;
    signBusy = true;
    const r = await backend.fleet.login(target.address, 'root', password);
    signBusy = false;
    password = '';
    if (!r.ok) {
      signFailure = signInError(r.error);
      return;
    }
    remember(target.address, { session: r.data.session });
    signing = null;
    await check(target);
  }

  async function signOut(r: FleetRouter) {
    const session = store[r.address]?.session;
    remember(r.address, { session: null });
    if (session) await backend.fleet.logout(r.address, session);
    await check(r);
  }

  /* ── let another Orbo router show this one ───────────────────────── */

  let seenApply: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seenApply !== null && k !== seenApply) void orbo.reload();
      seenApply = k;
    });
  });

  const sharing = $derived(shareOn(orbo.data));
  let shareBusy = $state(false);

  async function toggleShare(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    shareBusy = true;
    const r = await apply.stage(shareOps(input.checked), t('fleet.share.change'));
    shareBusy = false;
    if (r.ok) {
      toast({ tone: 'info', title: t('settings.staged'), body: t('settings.stagedBody') });
      void orbo.reload();
      return;
    }
    input.checked = sharing;
    const d = describeError(r.error);
    toast({
      tone: 'danger',
      title: t('settings.stageFailed'),
      body: r.error.kind === 'conflict' ? t('apply.conflict.stage') : `${d.reason} ${d.fix}`,
    });
  }

  const others = $derived(routers.length);
  const online = $derived(Object.values(views).filter((v) => v.state === 'signed-in').length);
</script>

{#snippet stats(ov: FleetOverview)}
  {@const mem = memoryPct(ov.memory)}
  <dl class="stats">
    <div>
      <dt>{t('fleet.stat.model')}</dt>
      <dd>{ov.model}</dd>
      <dd class="sub">{t('fleet.stat.version', { version: ov.version })}</dd>
    </div>
    <div>
      <dt>{t('fleet.stat.uptime')}</dt>
      <dd class="num">{duration(ov.uptime)}</dd>
    </div>
    <div>
      <dt>{t('fleet.stat.memory')}</dt>
      <dd class="num">{t('fleet.stat.memoryPct', { pct: mem })}</dd>
      <dd>
        <Meter
          value={mem}
          label={t('fleet.stat.memory')}
          tone={mem > 85 ? 'danger' : mem > 70 ? 'warning' : 'accent'}
        />
      </dd>
    </div>
    <div>
      <dt>{t('fleet.stat.clients')}</dt>
      <dd class="num">{ov.clients === undefined ? t('fleet.stat.unknown') : ov.clients}</dd>
    </div>
    <div>
      <dt>{t('fleet.stat.internet')}</dt>
      <dd>
        {#if ov.internet === undefined}
          {t('fleet.stat.unknown')}
        {:else}
          <Badge tone={ov.internet ? 'success' : 'danger'}>
            {t(ov.internet ? 'fleet.internet.up' : 'fleet.internet.down')}
          </Badge>
        {/if}
      </dd>
    </div>
  </dl>
{/snippet}

<div class="head">
  <div class="intro">
    <h2 class="title">
      {others === 0
        ? t('fleet.title.none')
        : others === 1
          ? t('fleet.title.one', { online })
          : t('fleet.title', { count: others, online })}
    </h2>
    <p class="muted small">{t('fleet.intro')}</p>
  </div>
  <Button variant="primary" icon="plus" onclick={openAdd}>{t('fleet.add')}</Button>
</div>

<div class="list">
  <Card
    as="article"
    class="router self"
    title={self ? self.hostname : t('fleet.self')}
    meta={t('fleet.self')}
  >
    {#snippet action()}
      <Badge tone="success">{t('fleet.state.here')}</Badge>
    {/snippet}
    {#if self}
      {@render stats(self)}
    {:else if board.error || info.error}
      <ErrorBanner
        error={(board.error ?? info.error)!}
        what={t('fleet.self')}
        onRetry={() => (board.reload(), info.reload())}
      />
    {:else}
      <LoadingSkeleton shape="card" what={t('fleet.self')} />
    {/if}
  </Card>

  {#if list.status === 'loading' && !list.data}
    <LoadingSkeleton shape="card" what={t('fleet.what')} />
  {:else if list.error && !list.data}
    <ErrorBanner
      error={list.error}
      what={t('fleet.what')}
      onRetry={list.reload}
      retrying={list.refreshing}
      at={list.failedAt}
    />
  {:else if !routers.length}
    <EmptyState icon="routers" title={t('fleet.empty.title')} body={t('fleet.empty.body')}>
      {#snippet action()}
        <Button icon="plus" onclick={openAdd}>{t('fleet.add')}</Button>
      {/snippet}
    </EmptyState>
  {:else}
    {#each routers as r (r.id)}
      {@const v = viewOf(r)}
      {@const badge = BADGE[v.state]}
      <Card as="article" class="router" title={displayName(r, v.overview)} meta={r.address}>
        {#snippet action()}
          <Badge tone={badge.tone}>{t(badge.key)}</Badge>
        {/snippet}
        {#if v.state === 'signed-in' && v.overview}
          {@render stats(v.overview)}
        {:else if v.state === 'signed-out'}
          <p class="muted small">{t('fleet.signedOut.text')}</p>
        {:else if v.state === 'unreachable'}
          <Banner tone="danger" flat>{t('fleet.unreachable.text')}</Banner>
        {:else if v.state === 'certificate'}
          <Banner tone="warning" flat>
            {t('fleet.certificate.text')}
            <a href={openUrl(r.address, protocol)} target="_blank" rel="noopener noreferrer">
              {t('fleet.certificate.link', { address: r.address })}
            </a>
          </Banner>
        {:else}
          <p class="muted small">{t('fleet.checking')}</p>
        {/if}
        <div class="row">
          {#if v.state === 'signed-in'}
            <Button size="sm" variant="ghost" icon="logout" onclick={() => void signOut(r)}>
              {t('fleet.signout')}
            </Button>
          {:else if v.state !== 'checking'}
            <Button
              size="sm"
              variant={v.state === 'signed-out' ? 'primary' : 'secondary'}
              icon="user"
              onclick={() => openSignIn(r)}
            >
              {t('fleet.signin')}
            </Button>
          {/if}
          <Button size="sm" icon="external" href={openUrl(r.address, protocol)} target="_blank">
            {t('fleet.open')}
          </Button>
          <Button size="sm" variant="ghost" onclick={() => openRename(r)}>{t('fleet.rename')}</Button>
          <Button size="sm" variant="danger-quiet" onclick={() => ((removing = r), (removeFailure = null))}>
            {t('fleet.remove')}
          </Button>
          <span class="muted tiny seen">
            {v.seen ? t('fleet.seen', { when: ago(v.seen, now) }) : t('fleet.seen.never')}
          </span>
        </div>
      </Card>
    {/each}
  {/if}
</div>

{#if routers.length}
  <Bulk {routers} {viewOf} sessionOf={(a) => store[a]?.session} onDone={() => void refresh()} />
{/if}

<div id="fleet-share" class="anchor" tabindex="-1">
  <Card title={t('fleet.share.title')}>
    <Toggle
      label={t('fleet.share.label')}
      description={t('fleet.share.text')}
      checked={sharing}
      disabled={shareBusy || !orbo.data}
      onchange={toggleShare}
    />
    {#if sharing}
      <Banner tone="warning" flat>{t('fleet.share.warning')}</Banner>
    {/if}
  </Card>
</div>

<Modal open={addOpen} title={t('fleet.add.title')} onClose={() => (addOpen = false)} busy={addBusy}>
  <form
    class="form"
    onsubmit={(e) => {
      e.preventDefault();
      void submitAdd();
    }}
  >
    <p class="muted small">{t('fleet.add.text')}</p>
    <TextField
      label={t('fleet.add.address')}
      hint={t('fleet.add.addressHint')}
      mono
      autocomplete="off"
      spellcheck={false}
      bind:value={addAddress}
      onblur={() => (addTouched = !!addAddress)}
      error={addIssue ?? addFailure ?? undefined}
    />
    <TextField
      label={t('fleet.add.name')}
      hint={t('fleet.add.nameHint')}
      maxlength={64}
      bind:value={addName}
    />
    <div class="actions">
      <Button variant="ghost" onclick={() => (addOpen = false)}>{t('settings.cancel')}</Button>
      <Button variant="primary" type="submit" disabled={addBusy || !addAddress.trim()}>
        {t('fleet.add')}
      </Button>
    </div>
  </form>
</Modal>

<Modal
  open={!!renaming}
  title={t('fleet.rename.title', {
    name: renaming ? displayName(renaming, views[renaming.id]?.overview) : '',
  })}
  onClose={() => (renaming = null)}
  busy={renameBusy}
>
  <form
    class="form"
    onsubmit={(e) => {
      e.preventDefault();
      void submitRename();
    }}
  >
    <TextField
      label={t('fleet.add.name')}
      hint={t('fleet.rename.hint')}
      maxlength={64}
      bind:value={renameValue}
      error={renameFailure ?? undefined}
    />
    <div class="actions">
      <Button variant="ghost" onclick={() => (renaming = null)}>{t('settings.cancel')}</Button>
      <Button variant="primary" type="submit" disabled={renameBusy}>{t('fleet.rename.save')}</Button>
    </div>
  </form>
</Modal>

<Modal
  open={!!removing}
  tone="danger"
  title={t('fleet.remove.title', {
    name: removing ? displayName(removing, views[removing.id]?.overview) : '',
  })}
  onClose={() => (removing = null)}
  busy={removeBusy}
>
  <p class="muted small">{t('fleet.remove.text')}</p>
  {#if removeFailure}
    <Banner tone="danger" flat>{removeFailure}</Banner>
  {/if}
  <div class="actions">
    <Button variant="ghost" onclick={() => (removing = null)}>{t('settings.cancel')}</Button>
    <Button variant="danger" disabled={removeBusy} onclick={() => void submitRemove()}>
      {t('fleet.remove')}
    </Button>
  </div>
</Modal>

<Modal
  open={!!signing}
  title={t('fleet.signin.title', { name: signing ? displayName(signing) : '' })}
  onClose={() => (signing = null)}
  busy={signBusy}
>
  <form
    class="form"
    onsubmit={(e) => {
      e.preventDefault();
      void submitSignIn();
    }}
  >
    <p class="muted small">{t('fleet.signin.text', { address: signing?.address ?? '' })}</p>
    <TextField label={t('fleet.signin.username')} value="root" readonly autocomplete="username" />
    <TextField
      label={t('fleet.signin.password')}
      type="password"
      autocomplete="current-password"
      bind:value={password}
      error={signFailure ?? undefined}
    />
    <div class="actions">
      <Button variant="ghost" onclick={() => (signing = null)}>{t('settings.cancel')}</Button>
      <Button variant="primary" type="submit" disabled={signBusy || !password}>{t('fleet.signin')}</Button>
    </div>
  </form>
</Modal>

<style>
  .head {
    display: flex;
    align-items: flex-start;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .intro {
    flex: 1 1 420px;
    min-width: 0;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 19px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .list {
    display: grid;
    gap: 16px;
    grid-template-columns: minmax(0, 1fr);
  }
  @media (min-width: 1180px) {
    .list {
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
  }
  .list > :global(*) {
    min-width: 0;
  }
  .stats {
    display: grid;
    gap: 12px 16px;
    grid-template-columns: repeat(auto-fill, minmax(140px, 1fr));
    margin: 0;
  }
  .stats div {
    min-width: 0;
  }
  .stats dt {
    font-size: 12px;
    line-height: 17px;
    color: var(--ink-muted);
  }
  .stats dd {
    margin: 2px 0 0;
    font-size: 14px;
    line-height: 20px;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .stats dd.sub {
    font-size: 12px;
    font-weight: 400;
    color: var(--ink-muted);
  }
  .row {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
    margin-top: auto;
  }
  .seen {
    margin-left: auto;
  }
  .anchor {
    display: flex;
    flex-direction: column;
    scroll-margin: 80px;
    outline: none;
  }
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .actions {
    display: flex;
    justify-content: flex-end;
    gap: 8px;
    margin-top: 6px;
  }
</style>
