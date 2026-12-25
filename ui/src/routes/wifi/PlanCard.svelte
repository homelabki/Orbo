<!--
  @component
  Channel plan (#356): channels, widths and power for this router and the access points that follow it, so
  that they do not disturb each other. Suggestions only. This router's own go through safe apply; an access
  point fetches what is sent to it within a minute and applies it through its own.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type Result, type WifiPlan, type WifiPlanRadio, type WifiPlanRouter } from '$api';
  import { t } from '$i18n';
  import { clockTime } from '$lib/apply/format';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { describeError } from '$lib/states/describe';
  import { stage } from '../internet/stage';
  import { bandLabel } from './format';
  import { planOps, type Configs } from './model';

  let { cfg }: { cfg: Configs } = $props();

  const POLL = 5000;
  const TONE = { sent: 'info', ok: 'success', failed: 'danger', refused: 'warning' } as const;

  let plan = $state<WifiPlan | null>(null);
  let busy = $state(false);
  let looking = $state(false);
  let failure = $state<string | null>(null);

  const waiting = $derived((plan?.routers ?? []).filter((r) => r.state === 'waiting').map((r) => r.name));
  const sent = $derived(!!plan?.routers.some((r) => r.order === 'sent'));
  const changes = (r: WifiPlanRouter) => r.radios.filter((x) => x.to);
  const todo = $derived((plan?.routers ?? []).filter((r) => changes(r).length && r.order !== 'sent'));

  /** Null when it went well, else what to say. */
  async function take(call: Promise<Result<WifiPlan>>): Promise<string | null> {
    const r = await call;
    if (r.ok) {
      plan = r.data;
      return null;
    }
    if (r.error.fields?.radios) return t('wifi.plan.changed');
    const d = describeError(r.error);
    return `${d.reason} ${d.fix}`;
  }

  $effect(() => {
    // A failed first read shows as no plan: asking for one says what is wrong.
    untrack(() => void take(backend.wifiSync.plan()));
  });

  // Asked again only while an access point has something to say.
  const pending = $derived(!!plan?.waiting || sent);
  $effect(() => {
    if (!pending) return;
    const id = setInterval(() => {
      if (!busy) void take(backend.wifiSync.plan());
    }, POLL);
    return () => clearInterval(id);
  });

  async function look() {
    busy = looking = true;
    failure = await take(backend.wifiSync.planLook());
    busy = looking = false;
  }

  async function applyOn(routers: WifiPlanRouter[]) {
    busy = true;
    failure = null;
    // The access points first: this router then sends nothing while its own change waits to be kept.
    for (const r of [...routers].sort((a, b) => Number(!a.id) - Number(!b.id))) {
      failure ??= r.id
        ? await take(
            backend.wifiSync.planSend(
              r.id,
              changes(r).map((x) => ({ radio: x.radio, ...x.to })),
            ),
          )
        : await stage(planOps(cfg, r.radios), t('wifi.plan.label'));
    }
    busy = false;
  }

  function now(x: WifiPlanRadio): string {
    return x.power
      ? t('wifi.plan.nowPower', { channel: x.channel, width: x.width, power: x.power })
      : t('wifi.plan.now', { channel: x.channel, width: x.width });
  }

  function suggested(x: WifiPlanRadio): string {
    const what = [
      x.to?.channel ? t('wifi.plan.toChannel', { channel: x.to.channel, width: x.to.width ?? x.width }) : '',
      x.to?.power ? t('wifi.plan.toPower', { power: x.to.power }) : '',
    ].filter(Boolean);
    return t('wifi.plan.to', { what: what.join(', ') });
  }
</script>

<Card
  title={t('wifi.plan.title')}
  meta={plan?.looked && !looking ? t('wifi.plan.looked', { time: clockTime(plan.looked) }) : undefined}
>
  {#snippet action()}
    {#if plan?.looked}
      <Button variant="ghost" size="sm" icon="refresh" onclick={look} disabled={busy || plan.waiting || sent}>
        {t(looking ? 'wifi.plan.looking' : 'wifi.plan.again')}
      </Button>
    {/if}
  {/snippet}
  <p class="muted">{t('wifi.plan.lead')}</p>
  {#if !plan?.looked}
    <p class="muted small">{t('wifi.plan.note')}</p>
    <div>
      <Button variant="primary" onclick={look} disabled={busy}>
        {t(looking ? 'wifi.plan.looking' : 'wifi.plan.make')}
      </Button>
    </div>
  {:else}
    {#if plan.waiting}
      <Banner tone="info">{t('wifi.plan.waiting', { names: waiting.join(', ') })}</Banner>
    {:else if !plan.routers.some((r) => r.radios.length)}
      <p>{t('wifi.plan.none')}</p>
    {:else if !plan.routers.some((r) => changes(r).length || r.state === 'silent')}
      <Banner tone="success">{t('wifi.plan.good')}</Banner>
    {/if}
    <ul class="routers">
      {#each plan.routers as r (r.id ?? '')}
        <li>
          <div class="top">
            <strong>{r.name}</strong>
            {#if !r.id}<span class="muted small">{t('wifi.plan.here')}</span>{/if}
            {#if r.order}<Badge tone={TONE[r.order]}>{t(`wifi.plan.order.${r.order}`)}</Badge>{/if}
            {#if changes(r).length && r.order !== 'sent'}
              <span class="go">
                <Button size="sm" disabled={busy} onclick={() => applyOn([r])}>
                  {r.id ? t('wifi.plan.send', { name: r.name }) : t('wifi.plan.apply')}
                </Button>
              </span>
            {/if}
          </div>
          {#if r.state === 'silent'}
            <p class="muted small">{t('wifi.plan.silent')}</p>
          {/if}
          {#if r.radios.length}
            <ul class="radios">
              {#each r.radios as x (x.radio)}
                <li>
                  <span class="band">{bandLabel(x.band)}</span>
                  <div class="pair">
                    <span class="what">
                      <span class="num">{now(x)}</span>
                      {#if x.with}
                        <span class="muted small">{t('wifi.plan.with', { names: x.with.join(', ') })}</span>
                      {/if}
                      {#if x.pinned}
                        <span class="muted small">{t(`wifi.plan.pinned.${x.pinned}`)}</span>
                      {/if}
                    </span>
                    <span class="what">
                      {#if x.to}
                        <strong class="num">{suggested(x)}</strong>
                        {#if x.dfs}<span class="muted small">{t('wifi.plan.dfs')}</span>{/if}
                      {:else if !plan.waiting}
                        <span class="muted">{t('wifi.plan.keep')}</span>
                      {/if}
                    </span>
                  </div>
                </li>
              {/each}
            </ul>
          {/if}
        </li>
      {/each}
    </ul>
    {#if plan.routers.some((r) => r.order === 'failed')}
      <p class="muted small">{t('wifi.plan.failedHint')}</p>
    {/if}
    {#if todo.length > 1}
      <div>
        <Button variant="primary" disabled={busy} onclick={() => applyOn(todo)}>{t('wifi.plan.all')}</Button>
      </div>
    {/if}
  {/if}
  {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
</Card>

<style>
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .routers > li {
    padding: 12px 0;
    border-top: 1px solid var(--border);
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .top {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px 10px;
    overflow-wrap: anywhere;
  }
  .go {
    margin-left: auto;
  }
  .radios {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .radios > li {
    display: flex;
    gap: 16px;
  }
  .pair {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-wrap: wrap;
    gap: 2px 16px;
  }
  .band {
    flex: 0 0 64px;
    font-weight: 600;
  }
  .what {
    flex: 1 1 220px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
</style>
