<!--
  @component
  One group (#57): its devices, Pause now / Pause for 1 hour (or Resume), the adult-content filter and a
  short summary. Every action stages into safe apply through `orbo.parental`.
-->
<script lang="ts">
  import { backend, type ParentalStatus } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { groupInput, groupView, when, type Group, type Known, type Model } from './model';
  import { stage } from './stage';

  interface Props {
    group: Group;
    model: Model;
    status: ParentalStatus | undefined;
    devices: Map<string, Known>;
    zone?: string;
    onedit: () => void;
  }

  let { group, model, status, devices, zone, onedit }: Props = $props();

  let busy = $state(false);
  let failure = $state<string | null>(null);

  const view = $derived(groupView(group, status, model));
  const now = $derived(status?.now ?? Math.floor(Date.now() / 1000));
  const st = $derived(view.state);
  const pausedNow = $derived(!!st?.blocked && st.reason === 'pause');
  const count = $derived(group.macs.length);
  const schedules = $derived(model.schedules.filter((s) => s.group === group.id));
  const on = $derived(schedules.filter((s) => s.enabled).length);

  async function act(fn: () => ReturnType<typeof backend.parental.pause>, review: boolean) {
    busy = true;
    const f = await stage(fn);
    busy = false;
    failure = f?.message ?? null;
    // A pause is meant to take effect now: go straight to the review dialog (Apply with rollback).
    if (!f && review && apply.state === 'staged') apply.openReview();
  }

  const pause = (minutes?: number) =>
    act(() => backend.parental.pause({ group: group.id, ...(minutes ? { minutes } : {}) }), true);
  const resume = () => act(() => backend.parental.resume({ group: group.id }), true);
  const setFilter = (adult: boolean) =>
    act(() => backend.parental.setGroup(groupInput(group, { filter: adult ? 'adult' : 'off' })), false);

  const note = $derived.by(() => {
    if (!group.enabled) return t('parental.group.offNote');
    if (!count) return t('parental.group.noDevices');
    if (pausedNow)
      return st?.until
        ? t('parental.pause.until', { when: when(st.until, now, zone) })
        : t('parental.pause.forever');
    if (st?.blocked)
      return st.until
        ? t('parental.pause.schedule', { schedule: view.scheduleName ?? '', when: when(st.until, now, zone) })
        : t('parental.pause.scheduleForever', { schedule: view.scheduleName ?? '' });
    return count === 1
      ? t('parental.pause.textOne')
      : count === 2
        ? t('parental.pause.textTwo')
        : t('parental.pause.text', { count });
  });
</script>

{#snippet edit()}
  <Button
    size="sm"
    variant="ghost"
    onclick={onedit}
    aria-label={t('parental.group.editAria', { name: group.name })}
  >
    {t('parental.group.edit')}
  </Button>
{/snippet}

<div id="group-{group.id}" class="wrap">
  <Card
    title={group.name}
    meta={count === 1 ? t('parental.group.deviceOne') : t('parental.group.devices', { count })}
    action={edit}
  >
    {#if view.tone !== 'success'}
      <div class="top">
        <Badge tone={view.tone} dot>{view.badge}</Badge>
      </div>
    {/if}
    {#if count}
      <ul class="chips" aria-label={t('parental.group.members', { name: group.name })}>
        {#each group.macs as mac (mac)}
          {const d = $derived(devices.get(mac))}
          <li class="chip">
            <span class="chip-ico"><Icon name="clients" size={14} /></span>
            <strong>{d?.name ?? mac}</strong>
            {#if d?.ip}<span class="mono muted">{d.ip}</span>{/if}
          </li>
        {/each}
      </ul>
    {/if}

    <div class="pause">
      {#if pausedNow}
        <Button variant="primary" size="lg" icon="power" disabled={busy || !group.enabled} onclick={resume}>
          {t('parental.resume')}
        </Button>
      {:else}
        <Button
          variant="primary"
          size="lg"
          icon="pause"
          disabled={busy || !group.enabled || !count}
          onclick={() => pause()}
        >
          {t('parental.pauseNow')}
        </Button>
        <Button size="lg" disabled={busy || !group.enabled || !count} onclick={() => pause(60)}>
          {t('parental.pauseHour')}
        </Button>
      {/if}
      <span class="muted small note">{note}</span>
    </div>

    {#if failure}
      <Banner tone="danger" title={t('parental.saveFailed')} flat>{failure}</Banner>
    {/if}

    <div>
      <Toggle
        label={t('parental.filter.label')}
        description={t('parental.filter.text')}
        checked={group.filter === 'adult'}
        disabled={busy}
        onchange={(e) => setFilter((e.currentTarget as HTMLInputElement).checked)}
      />
      <p class="muted tiny pending">{t('parental.filter.pending')}</p>
    </div>

    <div class="facts muted small">
      <span>
        {t('parental.facts.schedules')}
        <strong>
          {schedules.length
            ? t('parental.facts.schedulesOn', { on, count: schedules.length })
            : t('parental.facts.none')}
        </strong>
      </span>
      <span>
        {t('parental.facts.next')}
        <strong class="num">
          {st?.next_pause && group.enabled ? when(st.next_pause, now, zone) : t('parental.facts.none')}
        </strong>
      </span>
    </div>
  </Card>
</div>

<style>
  .wrap {
    display: flex;
    flex-direction: column;
  }
  .wrap > :global(*) {
    flex: 1;
  }
  .top {
    display: flex;
  }
  .chips {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .chip {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    min-height: 34px;
    padding: 0 12px 0 8px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    background: var(--surface-sunken);
    font-size: 13px;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .chip-ico {
    width: 22px;
    height: 22px;
    border-radius: 99px;
    background: var(--surface);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .pause {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px;
    padding: 16px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
  }
  .note {
    flex: 1 1 200px;
    line-height: 18px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .pending {
    margin-top: 6px;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .facts {
    display: flex;
    flex-wrap: wrap;
    gap: 6px 24px;
  }
  .facts strong {
    color: var(--ink);
  }
  @media (max-width: 480px) {
    .pause > :global(button) {
      flex: 1 1 100%;
    }
  }
</style>
