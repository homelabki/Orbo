<!--
  @component
  Change history (#399): the changes kept through safe apply, with the account, plain words, the UCI
  detail and Undo. Undo stages the earlier values and opens the review: it is applied with rollback and
  kept like any change. When it is not possible, the entry says why. Changes made outside Orbo show the
  files concerned, never an author. Links to Automatic backups (#255) for what differs from a copy.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type HistoryEntry } from '$api';
  import { t } from '$i18n';
  import { readOnly } from '$lib/access.svelte';
  import { apply } from '$lib/apply/apply.svelte';
  import { clockTime } from '$lib/apply/format';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import { dayMonth } from '$lib/dates';
  import { href } from '$lib/router.svelte';
  import { describeError } from '$lib/states/describe';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { area, line, titleOf, uci, whyNot } from './history';

  const PAGE = 20;
  const MAX = 60;
  let limit = $state(PAGE);
  const history = resource(() => backend.history.list({ limit }));
  const entries = $derived(history.data?.entries ?? []);

  // Read again after each safe-apply step (kept, reverted…).
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) void history.reload();
      seen = k;
    });
  });

  function more() {
    limit = MAX;
    void history.reload();
  }

  const when = (time: number) => `${dayMonth(time)}, ${clockTime(time)}`;
  const whenOf = (id: number) => {
    const e = entries.find((x) => x.id === id);
    return e ? when(e.time) : null;
  };
  const byline = (e: HistoryEntry) =>
    e.source === 'automatic'
      ? t('history.automatic')
      : e.user
        ? t('history.by', { user: e.user })
        : t('history.unknown');
  const count = (n: number) => t(n === 1 ? 'history.count.one' : 'history.count.other', { n });

  let busy = $state<number | null>(null);
  async function undo(e: HistoryEntry) {
    busy = e.id;
    // The router takes labels up to 120 bytes.
    const label = t('history.undoLabel', { what: titleOf(e).slice(0, 70) });
    const r = await apply.stageVia(() => backend.history.undo(e.id, label));
    busy = null;
    if (r.ok) return apply.openReview();
    const { error } = r;
    const now = error.fields?.id;
    toast({
      tone: 'danger',
      title: t('history.undo.failed'),
      body:
        error.fields?.changes === 'pending'
          ? t('history.undo.pending')
          : error.kind === 'conflict'
            ? t('apply.conflict.stage')
            : error.kind === 'invalid' && now === 'changed'
              ? t('history.no.changedOutside')
              : describeError(error).reason,
    });
    void history.reload();
  }
</script>

<div class="grid">
  <div class="w8" id="changes">
    {#if history.status === 'loading' && !history.data}
      <LoadingSkeleton shape="card" what={t('history.what')} />
    {:else if !history.data && history.error}
      <ErrorBanner
        error={history.error}
        what={t('history.what')}
        reassure
        at={history.failedAt}
        retrying={history.refreshing}
        onRetry={history.reload}
      />
    {:else}
      <Card title={t('history.title')} meta={t('history.meta')}>
        {#if !entries.length}
          <p class="muted small">{t('history.empty')}</p>
        {/if}
        <ol class="entries" aria-label={t('history.title')}>
          {#each entries as e (e.id)}
            {const why = $derived(whyNot(e, whenOf))}
            {const undone = $derived(e.undo.reason === 'undone')}
            <li data-entry={e.id}>
              <span class={['ico', e.source === 'outside' && 'warning']}>
                <Icon
                  name={e.source === 'outside' ? 'external' : e.source === 'orbo' ? 'user' : 'refresh'}
                  size={16}
                />
              </span>
              <div class="main">
                <div class="top">
                  <div class="what">
                    <strong>{titleOf(e)}</strong>
                    <span class="muted small">
                      <span class="num">{when(e.time)}</span>
                      {#if e.source !== 'outside'}· {byline(e)} · {count(e.count ?? 0)}{/if}
                    </span>
                  </div>
                  {#if e.source === 'outside'}
                    <Badge tone="warning">{t('history.outside.badge')}</Badge>
                  {:else if undone}
                    <Badge>{t('history.undone.badge')}</Badge>
                  {:else if e.undo.possible && !readOnly()}
                    <Button
                      size="sm"
                      disabled={busy !== null || apply.active}
                      aria-label={t('history.undoOf', { what: titleOf(e) })}
                      onclick={() => undo(e)}
                    >
                      {t('history.undo')}
                    </Button>
                  {/if}
                </div>
                {#if e.source === 'outside'}
                  <p class="muted small">
                    {t('history.outside.text', { list: (e.configs ?? []).map(area).join(', ') })}
                  </p>
                {:else}
                  {#if why}<p class="muted small">{why}</p>{/if}
                  <details>
                    <summary>{t('history.details')}</summary>
                    <ul class="lines small">
                      {#each e.changes ?? [] as c, i (i)}<li>{line(c)}</li>{/each}
                    </ul>
                    {#if e.truncated}
                      <p class="muted small">
                        {t('history.truncated', { shown: e.changes?.length ?? 0, n: e.count ?? 0 })}
                      </p>
                    {/if}
                    {#if e.backup}
                      <p class="small">
                        <a href={href(`/maintenance?compare=${e.backup}`)}>{t('history.backup')}</a>
                      </p>
                    {/if}
                    <details>
                      <summary>{t('history.uci')}</summary>
                      <pre class="mono">{(e.changes ?? []).flatMap(uci).join('\n')}</pre>
                    </details>
                  </details>
                {/if}
              </div>
            </li>
          {/each}
        </ol>
        {#if history.data?.more && limit < MAX}
          <Button onclick={more} disabled={history.refreshing}>{t('history.more')}</Button>
        {/if}
      </Card>
    {/if}
  </div>
  <div class="w4">
    <Card title={t('history.about.title')}>
      <p class="small">{t('history.about.text')}</p>
      <p class="small">{t('history.about.secrets')}</p>
      <p class="muted small">{t('history.about.where')}</p>
      <Button href={href('/maintenance')}>{t('history.about.backups')}</Button>
      <details>
        <summary>{t('logs.advanced')}</summary>
        <pre class="mono">{t('history.about.path')}</pre>
      </details>
    </Card>
  </div>
</div>

<style>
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
    .grid > .w8 {
      grid-column: span 8;
    }
    .grid > .w4 {
      grid-column: span 4;
    }
  }
  .entries {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .entries > li {
    display: flex;
    gap: 12px;
    padding: 12px 0;
    border-bottom: 1px solid var(--border);
  }
  .entries > li:last-child {
    border-bottom: 0;
  }
  .ico {
    width: 30px;
    height: 30px;
    flex-shrink: 0;
    border-radius: 99px;
    display: flex;
    align-items: center;
    justify-content: center;
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .ico.warning {
    background: var(--warning-tint);
    color: var(--warning);
  }
  .main {
    flex: 1;
    min-width: 0;
    display: grid;
    gap: 6px;
  }
  .top {
    display: flex;
    align-items: flex-start;
    justify-content: space-between;
    gap: 12px;
  }
  .what {
    display: grid;
    gap: 2px;
    min-width: 0;
    font-size: 14px;
    line-height: 20px;
    overflow-wrap: anywhere;
  }
  .lines {
    margin: 6px 0;
    padding-left: 18px;
    overflow-wrap: anywhere;
  }
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .main a {
    color: var(--accent-ink);
    text-decoration: underline;
  }
  summary {
    font-size: 13px;
    cursor: pointer;
  }
  pre {
    margin: 6px 0 0;
    font-size: 12px;
    line-height: 17px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
</style>
