<!--
  @component
  Blocklists: filtering on or off, each list with its domain count and last download, add a list by URL,
  the update schedule and "Update now". Lists are downloaded and compiled by the router's cron job, never
  in the browser; every setting is staged through `orbo.dns` into safe apply.
-->
<script lang="ts">
  import { backend, type DnsSchedule, type DnsStatus } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import Switch from '$lib/components/Switch.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { toast } from '$lib/toast.svelte';
  import { fieldError, isListUrl, listLine, listName, listsArg, scheduleOptions } from './model';
  import { stageDns, type Failure } from './stage';

  interface Props {
    status: DnsStatus;
    now: number;
    onreload: () => void;
  }

  let { status, now, onreload }: Props = $props();

  let filtering = $state(false);
  let on = $state<Record<string, boolean>>({});
  let schedule = $state<string>('daily');
  let base = '';
  function reset() {
    filtering = status.filtering;
    on = Object.fromEntries(status.lists.map((l) => [l.id, l.enabled]));
    schedule = status.schedule;
  }
  reset();
  $effect(() => {
    const k = JSON.stringify([status.filtering, status.schedule, status.lists.map((l) => [l.id, l.enabled])]);
    if (k === base) return;
    base = k;
    reset();
  });

  let busy = $state(false);
  let failure = $state<Failure | null>(null);
  let url = $state('');
  let urlError = $state<string | undefined>();
  let updating = $state(false);

  async function run(call: Parameters<typeof stageDns>[0]) {
    busy = true;
    failure = await stageDns(call);
    busy = false;
    if (failure) reset();
    return failure;
  }

  const setFiltering = (enabled: boolean) => run(() => backend.dns.setFiltering({ enabled }));
  const setSchedule = (s: string) => run(() => backend.dns.setFiltering({ schedule: s as DnsSchedule }));
  const setEnabled = (id: string, enabled: boolean) =>
    run(() =>
      backend.dns.setLists(listsArg(status, (ls) => ls.map((l) => (l.id === id ? { ...l, enabled } : l)))),
    );
  const remove = (id: string) =>
    run(() => backend.dns.setLists(listsArg(status, (ls) => ls.filter((l) => l.id !== id))));

  async function add(e: SubmitEvent) {
    e.preventDefault();
    const u = url.trim();
    urlError = undefined;
    if (!isListUrl(u)) return (urlError = t('dns.error.url'));
    if (status.lists.some((l) => l.url === u)) return (urlError = t('dns.error.exists'));
    if (status.lists.length >= 16) return (urlError = t('dns.error.tooManyLists'));
    const name = listName(
      u,
      status.lists.map((l) => l.name),
    );
    const f = await run(() =>
      backend.dns.setLists(listsArg(status, (ls) => [...ls, { name, url: u, enabled: true }])),
    );
    const code = f && Object.entries(f.fields).find(([k]) => k.endsWith('.url'))?.[1];
    if (code) urlError = fieldError(code);
    else if (!f) url = '';
  }

  async function updateNow() {
    updating = true;
    const r = await backend.dns.update();
    updating = false;
    if (r.ok) toast({ tone: 'info', title: t('dns.lists.queued'), body: t('dns.lists.queuedText') });
    else toast({ tone: 'danger', title: t('dns.lists.updateFailed'), body: r.error.message });
    onreload();
  }

  const inUse = $derived(status.lists.some((l) => l.status !== 'off'));
</script>

<Card
  title={t('dns.lists.title')}
  meta={status.lists.length === 1
    ? t('dns.lists.metaOne')
    : t('dns.lists.meta', { count: status.lists.length })}
>
  <Toggle
    label={t('dns.lists.filtering')}
    description={t('dns.lists.filteringText')}
    bind:checked={filtering}
    disabled={busy}
    onchange={(e) => setFiltering(e.currentTarget.checked)}
  />

  {#if status.lists.length}
    <ul class="rows" aria-label={t('dns.lists.title')}>
      {#each status.lists as l (l.id)}
        <li class="row">
          <span class="row-text">
            <strong>{l.name}</strong>
            <span class={['tiny', l.status === 'error' ? 'bad' : 'muted']}>{listLine(l, now)}</span>
            <span class="mono muted tiny url">{l.url}</span>
          </span>
          <Button
            size="sm"
            variant="ghost"
            icon="close"
            iconOnly
            disabled={busy}
            aria-label={t('dns.lists.remove', { name: l.name })}
            title={t('dns.lists.remove', { name: l.name })}
            onclick={() => remove(l.id)}
          />
          <Switch
            bind:checked={() => on[l.id] ?? l.enabled, (v) => (on[l.id] = v)}
            disabled={busy}
            aria-label={t('dns.lists.use', { name: l.name })}
            onchange={(e) => setEnabled(l.id, e.currentTarget.checked)}
          />
        </li>
      {/each}
    </ul>
  {:else}
    <p class="muted small">{t('dns.lists.none')}</p>
  {/if}

  <form class="inline" onsubmit={add}>
    <TextField
      class="grow"
      label={t('dns.lists.addLabel')}
      placeholder="https://example.org/blocklist.txt"
      mono
      inputmode="url"
      error={urlError}
      bind:value={url}
    />
    <Button type="submit" icon="plus" disabled={busy || !url.trim()}>{t('dns.lists.add')}</Button>
  </form>

  <div class="inline">
    <Select
      class="grow"
      label={t('dns.lists.schedule')}
      options={scheduleOptions(status.update_at)}
      bind:value={schedule}
      disabled={busy}
      onchange={(e) => setSchedule(e.currentTarget.value)}
    />
    <Button
      icon="refresh"
      disabled={updating || status.updating || status.queued || !inUse}
      onclick={updateNow}
    >
      {status.updating ? t('dns.lists.updating') : t('dns.lists.update')}
    </Button>
  </div>

  {#if failure && !urlError}
    <Banner tone="danger" flat>{failure.message}</Banner>
  {/if}
</Card>

<style>
  .rows {
    list-style: none;
    margin: 0;
    padding: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .row {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 8px 14px;
    border-bottom: 1px solid var(--border);
  }
  .row:last-child {
    border-bottom: 0;
  }
  .row-text {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-width: 0;
  }
  .url {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .muted {
    color: var(--ink-muted);
  }
  .bad {
    color: var(--danger);
  }
  .tiny {
    font-size: 12px;
  }
  .small {
    font-size: 13px;
    margin: 0;
  }
  .inline {
    display: flex;
    gap: 8px;
    align-items: flex-end;
  }
  .inline :global(.grow) {
    flex: 1;
    min-width: 0;
  }
  @media (max-width: 520px) {
    .inline {
      flex-direction: column;
      align-items: stretch;
    }
  }
</style>
