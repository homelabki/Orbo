<!--
  @component
  family (#263): everything a family account sees. Each parental group with Pause now / Pause for 1 hour
  or Resume (`orbo.parental pauseGroup` / `resumeGroup`, applied at once, no safe apply), and Sign out. No
  shell, no navigation; any other address says it is not available. Its own lazy chunk (App.svelte).
-->
<script lang="ts">
  import { onMount } from 'svelte';
  import { backend, type ApiError, type ParentalGroup, type ParentalStatus, type Result } from '$api';
  import { t } from '$i18n';
  import { access } from '$lib/access.svelte';
  import { href, route } from '$lib/router.svelte';
  import { describeError } from '$lib/states/describe';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import { when } from './model';

  let { onLogout }: { onLogout: () => void } = $props();

  let status = $state<ParentalStatus | null>(null);
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const here = $derived(route.segments[0]);
  const allowed = $derived(!here || here === 'dashboard' || here === 'parental');

  function show(r: Result<ParentalStatus>) {
    if (r.ok) status = r.data;
    failure = r.ok ? null : message(r.error);
  }

  function message(e: ApiError): string {
    if (e.kind === 'conflict') return t('family.busy');
    const d = describeError(e);
    return `${d.reason} ${d.fix}`;
  }

  async function act(call: () => Promise<Result<ParentalStatus>>) {
    busy = true;
    show(await call());
    busy = false;
  }

  onMount(() => void backend.parental.status().then(show));

  function note(g: ParentalGroup, now: number): string {
    const st = g.state;
    if (!st?.blocked) return '';
    if (st.reason === 'pause')
      return st.until
        ? t('parental.pause.until', { when: when(st.until, now) })
        : t('parental.pause.forever');
    return st.until ? t('family.until', { when: when(st.until, now) }) : '';
  }
</script>

<main class="family">
  <header>
    <Logo size={32} />
    <div class="who">
      <h1>{t('family.title')}</h1>
      <p class="muted">{t('family.text', { user: access.username })}</p>
    </div>
    <Button variant="ghost" icon="logout" onclick={onLogout}>{t('shell.logout')}</Button>
  </header>

  {#if !allowed}
    <Banner tone="warning" title={t('family.notAllowed')}>
      {#snippet actions()}
        <Button href={href('/')}>{t('family.back')}</Button>
      {/snippet}
    </Banner>
  {:else if !status}
    {#if failure}<Banner tone="danger" title={failure} />{:else}<Skeleton lines={4} announce />{/if}
  {:else}
    {#if failure}<Banner tone="danger" title={failure} />{/if}
    {#each status.groups as g (g.id)}
      {const paused = $derived(!!g.state?.blocked && g.state.reason === 'pause')}
      {const off = $derived(!g.enabled || !g.macs.length)}
      <Card
        title={g.name}
        meta={g.macs.length === 1
          ? t('parental.group.deviceOne')
          : t('parental.group.devices', { count: g.macs.length })}
      >
        <div class="row">
          <Badge
            tone={!g.enabled ? 'neutral' : paused ? 'warning' : g.state?.blocked ? 'info' : 'success'}
            dot
          >
            {t(
              !g.enabled
                ? 'parental.badge.off'
                : paused
                  ? 'parental.badge.paused'
                  : g.state?.blocked
                    ? 'parental.badge.offline'
                    : 'parental.badge.online',
            )}
          </Badge>
          <span class="muted">{note(g, status.now)}</span>
        </div>
        <div class="row">
          {#if paused}
            <Button
              variant="primary"
              size="lg"
              icon="power"
              readonlyOk
              disabled={busy}
              onclick={() => act(() => backend.parental.resumeGroup(g.id))}
            >
              {t('parental.resume')}
            </Button>
          {:else}
            <Button
              variant="primary"
              size="lg"
              icon="pause"
              readonlyOk
              disabled={busy || off}
              onclick={() => act(() => backend.parental.pauseGroup(g.id))}
            >
              {t('parental.pauseNow')}
            </Button>
            <Button
              size="lg"
              disabled={busy || off}
              onclick={() => act(() => backend.parental.pauseGroup(g.id, 60))}
            >
              {t('parental.pauseHour')}
            </Button>
          {/if}
        </div>
      </Card>
    {:else}
      <p class="muted">{t('family.empty')}</p>
    {/each}
  {/if}
</main>

<style>
  .family {
    display: flex;
    flex-direction: column;
    gap: 16px;
    max-width: 640px;
    margin: 0 auto;
    padding: 24px 16px;
  }
  header,
  .row {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px;
  }
  .who {
    flex: 1 1 200px;
  }
  h1 {
    margin: 0;
    font-size: 20px;
  }
  .muted {
    margin: 0;
    color: var(--ink-muted);
    font-size: 13px;
  }
</style>
