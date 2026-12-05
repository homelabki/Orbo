<!--
  @component
  Dual WAN (mwan3): failover or load balancing, the priority order or the shares, the health checks, and
  the failover history from the event recorder. Edits are a draft until "Save", which stages them.
-->
<script lang="ts">
  import type { EventList, WanOverview } from '$api';
  import { t } from '$i18n';
  import { href } from '$lib/router.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { eventTime, uplinkName } from './format';
  import HealthModal from './HealthModal.svelte';
  import { build, dualOps, weightErrors, type Configs, type DualSettings, type Policy } from './ops';
  import Segmented from '$lib/components/Segmented.svelte';
  import { fieldError, stage } from './stage';

  interface Props {
    cfg: Configs;
    overview: WanOverview;
    dual: DualSettings | null;
    events?: EventList;
  }

  let { cfg, overview, dual, events }: Props = $props();

  const key = (d: DualSettings | null) =>
    d ? JSON.stringify([d.policy, d.members.map((m) => [m.interface, m.weight])]) : '';

  let policy = $state<Policy>('failover');
  let order = $state<{ interface: DualSettings['members'][number]['interface']; weight: string }[]>([]);
  let base = '';
  function reset() {
    policy = dual?.policy ?? 'failover';
    order = (dual?.members ?? []).map((m) => ({ interface: m.interface, weight: String(m.weight) }));
    base = key(dual);
  }
  $effect(() => {
    if (key(dual) !== base) reset();
  });

  const draft = $derived<DualSettings | null>(
    dual && {
      ...dual,
      policy,
      members: order.map((m) => ({ interface: m.interface, weight: Number(m.weight) })),
    },
  );
  const dirty = $derived(!!dual && key(draft) !== key(dual));
  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);
  let health = $state(false);

  const name = (id: string) => uplinkName(id, cfg, overview);
  const primary = $derived(order[0] ? name(order[0].interface) : '');
  const backup = $derived(order[1] ? name(order[1].interface) : '');

  function moveUp(i: number) {
    const next = [...order];
    [next[i - 1], next[i]] = [next[i]!, next[i - 1]!];
    order = next;
  }

  async function save() {
    if (!draft) return;
    errors = weightErrors(draft);
    if (Object.keys(errors).length) return;
    busy = true;
    failure = await stage(
      build(cfg, (o) => dualOps(o, draft)),
      t('internet.label.policy'),
    );
    busy = false;
  }

  function cancel() {
    errors = {};
    failure = null;
    reset();
  }

  const DAY = 86400;
  const history = $derived((events?.events ?? []).slice(0, 6));
  const switches = $derived.by(() => {
    const since = Date.now() / 1000 - DAY;
    return (events?.events ?? []).filter((e) => e.severity === 'warning' && e.ts >= since).length;
  });
  const tag = (s: string) =>
    t(
      s === 'warning'
        ? 'internet.history.switched'
        : s === 'success'
          ? 'internet.history.recovered'
          : 'internet.history.event',
    );
  const tone = (s: string) =>
    s === 'warning' ? 'warning' : s === 'success' ? 'success' : s === 'error' ? 'danger' : 'neutral';
  const text = (key: string, params: Record<string, string | number>) =>
    t(key, { ...params, iface: name(String(params.iface ?? '')) });
</script>

<Card title={t('internet.policy.title')} meta="mwan3" class="policy">
  {#if !dual || !draft}
    <p class="muted">{t('internet.policy.single')}</p>
  {:else}
    <div class="set first" id="failover">
      <div class="set-text">
        <strong>{t('internet.policy.how')}</strong>
        <span class="desc">
          {policy === 'failover'
            ? t('internet.policy.failoverText', { primary, backup })
            : t('internet.policy.balanceText')}
        </span>
      </div>
      <Segmented
        plain
        label={t('internet.policy.mode')}
        bind:value={policy}
        options={[
          { value: 'failover', label: t('internet.policy.failover') },
          { value: 'balance', label: t('internet.policy.balance') },
        ]}
      />
    </div>

    <ol
      class="members"
      aria-label={t(policy === 'failover' ? 'internet.policy.order' : 'internet.policy.shares')}
    >
      {#each order as m, i (m.interface)}
        <li class="member">
          <span class="rank num" aria-hidden="true">{i + 1}</span>
          <strong class="mname">{name(m.interface)}</strong>
          {#if policy === 'failover'}
            <span class="muted small">{t(i === 0 ? 'internet.policy.first' : 'internet.policy.then')}</span>
            <Button
              size="sm"
              variant="ghost"
              icon="arrow-up"
              iconOnly
              disabled={i === 0}
              onclick={() => moveUp(i)}
            >
              {t('internet.policy.moveUp', { name: name(m.interface) })}
            </Button>
          {:else if m.interface === 'wwan' && order.length > 1}
            <span class="muted small">{t('internet.policy.backupOnly')}</span>
          {:else}
            <TextField
              label={t('internet.policy.weight', { name: name(m.interface) })}
              bind:value={order[i]!.weight}
              inputmode="numeric"
              error={fieldError(errors[`weight.${m.interface}`])}
              class="weight"
            />
          {/if}
        </li>
      {/each}
    </ol>
    {#if policy === 'balance'}
      <p class="desc">{t('internet.policy.weightHint')}</p>
    {/if}
    {#if dirty || failure}
      <div class="bar">
        {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
        <div class="bar-buttons">
          <Button onclick={cancel} disabled={busy}>{t('common.cancel')}</Button>
          <Button variant="primary" onclick={save} disabled={busy || !dirty}>{t('internet.stage')}</Button>
        </div>
      </div>
    {/if}

    <div class="set">
      <div class="set-text">
        <strong>{t('internet.health.title')}</strong>
        <span class="desc">{t('internet.health.text', { down: dual.health.down })}</span>
      </div>
      <div class="targets">
        <div class="ips">
          {#each dual.health.track_ip as ip (ip)}<Badge dot={false}>
              <span class="num">{ip}</span>
            </Badge>{/each}
        </div>
        <span class="muted small">
          {t('internet.health.summary', { interval: dual.health.interval, down: dual.health.down })}
        </span>
      </div>
      <Button size="sm" onclick={() => (health = true)} aria-label={t('internet.health.change')}>
        {t('internet.change')}
      </Button>
    </div>
  {/if}

  <div class="history">
    <div class="history-head">
      <strong>{t('internet.history.title')}</strong>
      <span class="muted small">
        {t(switches === 1 ? 'internet.history.count.one' : 'internet.history.count.other', { n: switches })}
      </span>
      <a class="link" href={href('/logs')}>{t('internet.history.all')}</a>
    </div>
    {#if history.length}
      <ul class="events">
        {#each history as e (e.id)}
          <li>
            <span class="num time">{eventTime(e.ts)}</span>
            <Badge tone={tone(e.severity)}>{tag(e.severity)}</Badge>
            <span class="etext">{text(e.key, e.params)}</span>
          </li>
        {/each}
      </ul>
    {:else}
      <p class="muted small">{t('internet.history.none')}</p>
    {/if}
  </div>
</Card>

{#if health && dual}
  <HealthModal {cfg} {dual} onclose={() => (health = false)} />
{/if}

<style>
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small,
  .desc {
    font-size: 12px;
    line-height: 16px;
  }
  .desc {
    color: var(--ink-muted);
    margin: 0;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .set {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 24px;
    padding: 14px 0 0;
    border-top: 1px solid var(--border);
  }
  .set.first {
    border-top: 0;
    padding-top: 0;
  }
  .set-text {
    flex: 1 1 240px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .members {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .member {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 48px;
    padding: 6px 12px;
  }
  .member + .member {
    border-top: 1px solid var(--border);
  }
  .rank {
    width: 22px;
    height: 22px;
    border-radius: 50%;
    background: var(--accent-tint);
    color: var(--accent-ink);
    font-size: 12px;
    font-weight: 700;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .mname {
    flex: 1;
    min-width: 0;
  }
  .member :global(.weight) {
    width: 140px;
  }
  .bar {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .bar-buttons {
    display: flex;
    justify-content: flex-end;
    gap: 8px;
  }
  .targets {
    display: flex;
    flex-direction: column;
    align-items: flex-end;
    gap: 6px;
  }
  .ips {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .history {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding-top: 14px;
    border-top: 1px solid var(--border);
  }
  .history-head {
    display: flex;
    align-items: center;
    gap: 10px;
    flex-wrap: wrap;
  }
  .link {
    margin-left: auto;
    font-size: 13px;
    color: var(--accent);
    min-height: 24px;
    display: inline-flex;
    align-items: center;
  }
  .link:hover {
    color: var(--accent-hover);
  }
  .events {
    list-style: none;
    margin: 0;
    padding: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .events li {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 10px 12px;
    font-size: 13px;
  }
  .events li + li {
    border-top: 1px solid var(--border);
  }
  .time {
    min-width: 44px;
    font-weight: 600;
  }
  .etext {
    flex: 1;
    min-width: 0;
  }
  @media (max-width: 639px) {
    .targets {
      align-items: flex-start;
    }
    .events li {
      flex-wrap: wrap;
    }
    .etext {
      flex-basis: 100%;
    }
  }
  @media (pointer: coarse) {
    .link {
      min-height: var(--touch-target);
    }
  }
</style>
