<!--
  @component
  Known malicious addresses (#364): banIP on or off, the lists, what they blocked, the allow list. Every
  change goes straight to `orbo.banip` (not safe apply: the local network is never filtered) and answers
  at once; while the router loads the lists the status is read every 2 s. Without banIP the install card
  takes its place.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type ApiError, type BanipList, type BanipStatus, type Result } from '$api';
  import { t } from '$i18n';
  import { clockTime } from '$lib/apply/format';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { describeError } from '$lib/states/describe';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';

  const status = resource(() => backend.banip.status(), { poll: 30_000 });
  const s = $derived(status.data);

  // After an install; the install card names the package and its size from the feature list.
  let seen: string | undefined;
  $effect(() => {
    const phase = features.installs.banip?.phase;
    untrack(() => {
      if (phase !== seen && phase === 'done') void status.reload();
      seen = phase;
    });
  });
  $effect(() => {
    if (s && !s.installed) void features.ensure();
  });
  $effect(() => {
    if (s?.state !== 'loading') return;
    const timer = setInterval(() => void status.reload(), 2000);
    return () => clearInterval(timer);
  });

  let busy = $state(false);
  let error = $state.raw<ApiError | null>(null);
  /** The lists ticked here and not saved yet; null: as on the router. */
  let draft = $state.raw<string[] | null>(null);
  let address = $state('');
  let name = $state('');

  const saved = $derived(s?.lists.filter((l) => l.selected).map((l) => l.id) ?? []);
  // Nothing chosen yet: the recommended ones are ticked.
  const chosen = $derived(
    draft ??
      (saved.length || s?.enabled ? saved : (s?.lists.filter((l) => l.recommended).map((l) => l.id) ?? [])),
  );
  const dirty = $derived(!!draft && (draft.length !== saved.length || draft.some((l) => !saved.includes(l))));
  const missing = $derived(s?.state === 'active' ? s.lists.filter((l) => l.selected && !l.loaded) : []);
  const needed = $derived(
    (s?.memory?.base ?? 0) +
      (s?.lists.reduce((n, l) => n + (chosen.includes(l.id) && !l.loaded ? l.memory : 0), 0) ?? 0),
  );

  const count = (n: number) => n.toLocaleString();
  const title = (l: BanipList) => (l.known ? t(`firewall.banip.list.${l.id}`) : l.id);

  /** The message for a refused change. */
  const failure = $derived.by(() => {
    if (!error || error.fields?.address) return null;
    if (error.fields?.lists) return t('firewall.banip.error.lists');
    if (error.fields?.memory) return t(`firewall.banip.error.memory.${error.fields.memory}`);
    const d = describeError(error);
    return `${d.reason} ${d.fix}`;
  });
  const addressError = $derived(
    error?.fields?.address ? t(`firewall.banip.error.address.${error.fields.address}`) : undefined,
  );

  async function run(call: Promise<Result<BanipStatus>>): Promise<boolean> {
    busy = true;
    error = null;
    const r = await call;
    if (r.ok) await status.reload();
    else error = r.error;
    busy = false;
    return r.ok;
  }

  async function toggle(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    if (await run(backend.banip.setEnabled(input.checked, input.checked ? chosen : undefined))) draft = null;
    else input.checked = !!s?.enabled;
  }

  function pick(id: string, on: boolean) {
    error = null;
    draft = on ? [...chosen, id] : chosen.filter((l) => l !== id);
  }

  async function save() {
    if (await run(backend.banip.setLists(chosen))) draft = null;
  }

  async function allow(e: SubmitEvent) {
    e.preventDefault();
    if (await run(backend.banip.addAllow(address.trim(), name.trim()))) address = name = '';
  }
</script>

<div id="banip" class="anchor" tabindex="-1">
  {#if !s && status.status === 'loading'}
    <LoadingSkeleton shape="card" what={t('firewall.banip.what')} />
  {:else if !s}
    {#if status.error}
      <ErrorBanner
        error={status.error}
        what={t('firewall.banip.what')}
        at={status.failedAt}
        retrying={status.refreshing}
        onRetry={status.reload}
      />
    {/if}
  {:else if !s.installed}
    <InstallCard feature="banip" />
  {:else}
    <Card title={t('firewall.banip.title')} meta={t(`firewall.banip.state.${s.state}`)}>
      <Toggle
        label={t('firewall.banip.toggle')}
        description={t('firewall.banip.toggleText')}
        checked={s.enabled}
        disabled={busy}
        onchange={toggle}
      />
      {#if failure}
        <Banner tone="danger" flat>
          {failure}
          {#if error?.fields?.memory && s.memory}
            {t('firewall.banip.memory', { needed, available: s.memory.available })}
          {/if}
        </Banner>
      {/if}
      {#if s.state === 'loading'}
        <Banner flat>{t('firewall.banip.loading')}</Banner>
      {:else if s.state === 'error'}
        <Banner tone="danger" title={t('firewall.banip.reason.title')} flat>
          {t(`firewall.banip.reason.${s.reason ?? 'stopped'}`)}
          {#snippet actions()}
            <Button icon="refresh" disabled={busy} onclick={() => run(backend.banip.setEnabled(true))}>
              {t('common.retry')}
            </Button>
          {/snippet}
        </Banner>
      {:else if missing.length}
        <Banner tone="warning" flat>
          {t('firewall.banip.missing', { lists: missing.map(title).join(', ') })}
        </Banner>
      {/if}
      {#if s.custom}<p class="muted small">{t('firewall.banip.custom')}</p>{/if}

      {#if s.state === 'active'}
        <div class="stats">
          <Stat
            label={t('firewall.banip.blocked')}
            value={count(s.blocked)}
            sub={t('firewall.banip.blockedSub')}
          />
          {#if s.entries !== undefined}
            <Stat
              label={t('firewall.banip.entries')}
              value={count(s.entries)}
              sub={t('firewall.banip.entriesSub')}
            />
          {/if}
          {#if s.loaded_at}
            <Stat
              label={t('firewall.banip.loaded')}
              value={clockTime(s.loaded_at)}
              sub={t('firewall.banip.loadedSub')}
            />
          {/if}
        </div>
      {/if}

      <div class="cols">
        <fieldset disabled={busy}>
          <legend>{t('firewall.banip.lists')}</legend>
          {#each s.lists as l (l.id)}
            <label class="list">
              <input
                type="checkbox"
                checked={chosen.includes(l.id)}
                onchange={(e) => pick(l.id, e.currentTarget.checked)}
              />
              <span class="text">
                <span class="name">
                  <strong>{title(l)}</strong>
                  {#if l.recommended}
                    <Badge tone="info" dot={false}>{t('firewall.banip.recommended')}</Badge>
                  {/if}
                  {#if l.loaded}
                    <span class="muted tiny num">
                      {t('firewall.banip.listBlocked', { count: count(l.inbound + l.outbound) })}
                    </span>
                  {/if}
                </span>
                <span class="muted tiny">
                  {l.known
                    ? t(`firewall.banip.list.${l.id}.text`)
                    : (l.description ?? t('firewall.banip.listOther'))}
                </span>
              </span>
            </label>
          {/each}
          {#if s.enabled}
            <div class="row">
              {#if dirty}
                <Button variant="primary" size="sm" disabled={busy} onclick={save}>
                  {t('firewall.banip.save')}
                </Button>
              {/if}
              <Button
                size="sm"
                icon="refresh"
                disabled={busy || s.state === 'loading'}
                onclick={() => run(backend.banip.update())}
              >
                {t('firewall.banip.refresh')}
              </Button>
            </div>
          {/if}
        </fieldset>

        <div class="allow">
          <h3>{t('firewall.banip.allow')}</h3>
          <p class="muted small">{t('firewall.banip.auto')}</p>
          {#if s.automatic.length}
            <details>
              <summary>{t('firewall.banip.autoShow')}</summary>
              <p class="mono muted">{s.automatic.join(', ')}</p>
            </details>
          {/if}
          {#if s.allow.length}
            <ul aria-label={t('firewall.banip.allow')}>
              {#each s.allow as a (a.address)}
                <li>
                  <span class="mono">{a.address}</span>
                  {#if a.name}<span class="muted small">{a.name}</span>{/if}
                  <button
                    type="button"
                    class="x"
                    disabled={busy}
                    aria-label={t('firewall.banip.allowRemove', { address: a.address })}
                    title={t('firewall.banip.allowRemove', { address: a.address })}
                    onclick={() => run(backend.banip.removeAllow(a.address))}
                  >
                    <Icon name="close" size={14} />
                  </button>
                </li>
              {/each}
            </ul>
          {:else}
            <p class="muted small">{t('firewall.banip.allowNone')}</p>
          {/if}
          <form onsubmit={allow}>
            <TextField
              label={t('firewall.banip.allowAddress')}
              placeholder="203.0.113.7"
              mono
              error={addressError}
              bind:value={address}
            />
            <TextField label={t('firewall.banip.allowName')} maxlength={40} bind:value={name} />
            <Button type="submit" icon="plus" disabled={busy || !address.trim()}>
              {t('firewall.banip.allowAdd')}
            </Button>
          </form>
        </div>
      </div>
    </Card>
  {/if}
</div>

<style>
  .anchor {
    display: flex;
    flex-direction: column;
    scroll-margin: 80px;
    outline: none;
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
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
    overflow-wrap: anywhere;
  }
  .stats {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 170px), 1fr));
    gap: 10px;
  }
  .cols {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 320px), 1fr));
    gap: 16px 24px;
  }
  fieldset {
    border: 0;
    margin: 0;
    padding: 0;
    min-width: 0;
  }
  legend,
  h3 {
    margin: 0;
    padding: 0;
    font-size: 14px;
    line-height: 20px;
    font-weight: 600;
  }
  .list {
    display: flex;
    align-items: flex-start;
    gap: 10px;
    min-height: var(--touch-target);
    padding: 8px 0;
    border-bottom: 1px solid var(--border);
    cursor: pointer;
  }
  .list input {
    width: 18px;
    height: 18px;
    margin: 1px 0 0;
    flex: none;
    accent-color: var(--accent);
  }
  .text {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .name {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 8px;
    font-size: 13px;
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin-top: 12px;
  }
  .allow {
    display: flex;
    flex-direction: column;
    gap: 10px;
    min-width: 0;
  }
  summary {
    line-height: 24px;
    cursor: pointer;
    font-size: 13px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  li {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 2px 10px;
    padding: 6px 6px 6px 12px;
    border-bottom: 1px solid var(--border);
  }
  li:last-child {
    border-bottom: 0;
  }
  .x {
    width: 26px;
    height: 26px;
    margin-left: auto;
    border: 0;
    border-radius: 99px;
    background: transparent;
    color: var(--ink-muted);
    display: flex;
    align-items: center;
    justify-content: center;
    cursor: pointer;
  }
  .x:hover {
    background: var(--border);
    color: var(--ink);
  }
  .x:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  form {
    display: flex;
    flex-direction: column;
    align-items: stretch;
    gap: 8px;
  }
  @media (pointer: coarse) {
    summary {
      line-height: var(--touch-target);
    }
    .x {
      width: var(--touch-target);
      height: var(--touch-target);
    }
  }
</style>
