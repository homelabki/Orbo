<!--
  @component
  Parental controls (#57): groups of devices with weekly offline schedules, Pause now / for 1 hour,
  per-device pauses and adult-content filtering per group. The router enforces it all (nftables + cron,
  `orbo.parental`, #58) even with no browser open; every change is staged into safe apply.
  Config comes from `uci get orbo_parental` (the caller's view, staged changes included), what is
  enforced right now from `orbo.parental status`.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, ok, type Result, type UciConfig } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import DevicesCard from './DevicesCard.svelte';
  import GroupCard from './GroupCard.svelte';
  import GroupModal from './GroupModal.svelte';
  import { headline, known, parse, uciText, type Group, type Schedule } from './model';
  import ScheduleCard from './ScheduleCard.svelte';
  import ScheduleModal from './ScheduleModal.svelte';

  async function loadView(): Promise<Result<UciConfig>> {
    const r = await backend.uci.get('orbo_parental');
    return r.ok || r.error.kind !== 'not-found' ? r : ok({});
  }

  const view = resource(loadView);
  const status = resource(() => backend.parental.status(), { poll: 30_000 });
  const leases = resource(() => backend.hosts.leases(), { poll: 60_000 });
  const hints = resource(() => backend.hosts.hints());
  const system = resource(() => backend.uci.get('system'));

  // Read both again after each safe-apply step (staged, applied, kept, reverted, rolled back).
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void view.reload();
        void status.reload();
      }
      seen = k;
    });
  });

  const model = $derived(parse(view.data));
  const devices = $derived(known(leases.data?.dhcp_leases, hints.data, model));
  const zone = $derived.by(() => {
    const s = Object.values(system.data ?? {}).find((x) => x['.type'] === 'system');
    return typeof s?.zonename === 'string' && s.zonename ? s.zonename.replace(/ /g, '_') : undefined;
  });
  const head = $derived(headline(model.groups, status.data, model, zone));

  type Dialog = { kind: 'group'; group?: Group } | { kind: 'schedule'; group: Group; schedule?: Schedule };
  let dialog = $state<Dialog | null>(null);
</script>

{#snippet create()}
  <Button icon="plus" onclick={() => (dialog = { kind: 'group' })}>{t('parental.group.create')}</Button>
{/snippet}

{#if view.status === 'loading' && !view.data}
  <LoadingSkeleton shape="grid" count={2} what={t('parental.what')} />
{:else if !view.data}
  {#if view.error}
    <ErrorBanner
      error={view.error}
      what={t('parental.what')}
      reassure
      at={view.failedAt}
      retrying={view.refreshing}
      onRetry={view.reload}
    />
  {/if}
{:else}
  <div class="head">
    <span class="ico"><Icon name="parental" size={22} /></span>
    <div class="head-text">
      <h2 class="title">{head.title}</h2>
      <span class="muted small">{t('parental.head.text')}</span>
    </div>
    <Badge tone={head.tone}>{head.badge}</Badge>
  </div>

  {#if status.error && !status.data}
    <ErrorBanner
      error={status.error}
      what={t('parental.statusWhat')}
      retrying={status.refreshing}
      onRetry={status.reload}
    />
  {:else if status.data?.error}
    <p class="warn small" role="status">{t('parental.syncError', { error: status.data.error })}</p>
  {/if}

  <div class="grid">
    {#each model.groups as g, i (g.id)}
      <div class="wide">
        <GroupCard
          group={g}
          {model}
          status={status.data}
          {devices}
          {zone}
          onedit={() => (dialog = { kind: 'group', group: g })}
        />
      </div>
      {#if i === model.groups.length - 1}
        <div class="narrow">
          <Card title={t('parental.another.title')}>
            <EmptyState
              icon="parental"
              title={t('parental.another.heading')}
              body={t('parental.another.text')}
              action={create}
            />
          </Card>
        </div>
      {/if}
      <div class="full" id={i === 0 ? 'parental-schedule' : undefined}>
        <ScheduleCard
          group={g}
          schedules={model.schedules.filter((s) => s.group === g.id)}
          status={status.data}
          {zone}
          onadd={() => (dialog = { kind: 'schedule', group: g })}
          onedit={(s) => (dialog = { kind: 'schedule', group: g, schedule: s })}
        />
      </div>
    {:else}
      <div class="full">
        <Card>
          <EmptyState
            icon="parental"
            title={t('parental.empty.title')}
            body={t('parental.empty.text')}
            action={create}
          />
        </Card>
      </div>
    {/each}

    <div class="devices">
      <DevicesCard {model} status={status.data} {devices} />
    </div>

    <details class="advanced" open>
      <summary>
        <strong>{t('parental.advanced.title')}</strong>
        <span class="muted small">{t('parental.advanced.text')}</span>
      </summary>
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <pre tabindex="0" aria-label={t('parental.advanced.title')}>{uciText(view.data) ||
          t('parental.advanced.empty')}</pre>
    </details>
  </div>

  {#if dialog?.kind === 'group'}
    <GroupModal group={dialog.group} devices={[...devices.values()]} onclose={() => (dialog = null)} />
  {:else if dialog?.kind === 'schedule'}
    <ScheduleModal group={dialog.group} schedule={dialog.schedule} onclose={() => (dialog = null)} />
  {/if}
{/if}

<style>
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: var(--radius-md);
    background: var(--accent-tint);
    color: var(--accent);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .head-text {
    flex: 1 1 320px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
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
  }
  .warn {
    margin: 0;
    color: var(--ink);
    background: var(--warning-tint);
    border-radius: var(--radius-md);
    padding: 10px 14px;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: stretch;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .grid > * > :global(*) {
    flex: 1;
  }
  @container page (min-width: 1000px) {
    .wide {
      grid-column: span 8;
    }
    .narrow {
      grid-column: span 4;
    }
    .devices {
      grid-column: span 7;
    }
    .advanced {
      grid-column: span 5;
      align-self: start;
    }
  }
  .advanced {
    display: block;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    padding: 14px 20px;
  }
  summary {
    cursor: pointer;
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 10px;
    min-height: 24px;
  }
  pre {
    margin: 12px 0 0;
    padding: 12px 14px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    color: var(--ink);
    white-space: pre;
    overflow-x: auto;
    max-height: 480px;
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
