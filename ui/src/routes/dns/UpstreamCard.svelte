<!--
  @component
  Upstream DNS: DNS-over-HTTPS on or off, its primary and secondary providers (reorder, remove, add), or,
  with it off, the internet provider's servers or servers the user picks. Every change is staged through
  `orbo.dns setUpstream` into safe apply.
-->
<script lang="ts">
  import { backend, type DnsStatus, type DnsUpstreamSet, type DohProvider } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import { features } from '$lib/states/features.svelte'; // router packages (#403)
  import InstallCard from '$lib/states/InstallCard.svelte';
  import { dohArg, fieldError, splitList } from './model';
  import ProviderModal from './ProviderModal.svelte';
  import { stageDns, type Failure } from './stage';

  interface Props {
    status: DnsStatus;
    onreload?: () => void;
  }

  let { status, onreload }: Props = $props();

  const up = $derived(status.upstream);
  let doh = $state(false);
  let plain = $state<'provider' | 'custom'>('provider');
  let servers = $state('');
  let base = '';
  function reset() {
    doh = up.mode === 'encrypted';
    plain = up.mode === 'custom' ? 'custom' : 'provider';
    servers = up.servers.join(', ');
  }
  reset();
  $effect(() => {
    const k = JSON.stringify([up.mode, up.servers]);
    if (k === base) return;
    base = k;
    reset();
  });

  // router packages (#403): installed from here or meanwhile.
  $effect(() => void features.ensure());
  const dohThere = $derived(features.get('doh')?.installed === true);
  $effect(() => {
    if (dohThere && !up.doh_available) onreload?.();
  });

  let busy = $state(false);
  let failure = $state<Failure | null>(null);
  let adding = $state(false);

  async function send(u: DnsUpstreamSet) {
    busy = true;
    failure = await stageDns(() => backend.dns.setUpstream(u));
    busy = false;
    if (failure && !Object.keys(failure.fields).some((k) => k.startsWith('servers'))) reset();
    return failure;
  }

  function toggle(on: boolean) {
    void send(on ? { mode: 'encrypted' } : { mode: 'provider' });
  }

  function pickPlain(v: 'provider' | 'custom') {
    if (v === 'provider') void send({ mode: 'provider' });
  }

  const serverError = $derived.by(() => {
    const f = failure?.fields ?? {};
    const k = Object.keys(f).find((x) => x === 'servers' || x.startsWith('servers.'));
    return k ? fieldError(f[k]) : undefined;
  });

  const serversDirty = $derived(splitList(servers).join(',') !== up.servers.join(','));

  function saveServers(e: SubmitEvent) {
    e.preventDefault();
    void send({ mode: 'custom', servers: splitList(servers) });
  }

  function reorder(list: DohProvider[]) {
    void send({ mode: 'encrypted', doh: dohArg(list) });
  }

  const running = $derived(
    up.doh_running
      ? { tone: 'success' as const, label: t('dns.up.running') }
      : apply.pending > 0
        ? { tone: 'info' as const, label: t('dns.up.afterApply') }
        : { tone: 'warning' as const, label: t('dns.up.notRunning') },
  );
</script>

<Card title={t('dns.up.title')} meta={t('dns.up.meta')}>
  {#snippet action()}
    {#if up.mode === 'encrypted' && up.doh.length < 2}
      <Button size="sm" variant="ghost" icon="plus" disabled={busy} onclick={() => (adding = true)}>
        {t('dns.up.add')}
      </Button>
    {/if}
  {/snippet}

  <!-- router packages (#403): the package is optional -->
  {#if up.doh_pending}
    <Banner tone="info" title={t('dns.up.pending')}>{t('dns.up.pendingText')}</Banner>
  {/if}
  {#if !up.doh_available}
    <InstallCard feature="doh" />
  {/if}

  <Toggle
    label={t('dns.up.doh')}
    description={t('dns.up.dohText')}
    bind:checked={doh}
    disabled={busy || !up.doh_available}
    onchange={(e) => toggle(e.currentTarget.checked)}
  />

  {#if up.mode === 'encrypted'}
    <ul class="rows" aria-label={t('dns.up.providers')}>
      {#each up.doh as p, i (p.port)}
        <li class="row">
          <span class="row-text">
            <span class="row-head">
              <strong>{p.name}</strong>
              <span class="muted tiny">{i === 0 ? t('dns.up.primary') : t('dns.up.secondary')}</span>
            </span>
            <span class="mono muted tiny">{p.url}{p.bootstrap[0] ? ` · ${p.bootstrap[0]}` : ''}</span>
          </span>
          <Badge tone={running.tone}>{running.label}</Badge>
          <span class="row-actions">
            {#if i > 0}
              <Button
                size="sm"
                variant="ghost"
                icon="arrow-up"
                iconOnly
                disabled={busy}
                aria-label={t('dns.up.makePrimary', { name: p.name })}
                title={t('dns.up.makePrimary', { name: p.name })}
                onclick={() => reorder([p, ...up.doh.filter((x) => x !== p)])}
              />
            {/if}
            {#if up.doh.length > 1}
              <Button
                size="sm"
                variant="ghost"
                icon="close"
                iconOnly
                disabled={busy}
                aria-label={t('dns.up.remove', { name: p.name })}
                title={t('dns.up.remove', { name: p.name })}
                onclick={() => reorder(up.doh.filter((x) => x !== p))}
              />
            {/if}
          </span>
        </li>
      {/each}
    </ul>
    <p class="muted tiny note">
      {up.doh.length > 1
        ? t('dns.up.fallback', { a: up.doh[0]!.name, b: up.doh[1]!.name })
        : t('dns.up.single')}
    </p>
  {:else}
    <Segmented
      plain
      label={t('dns.up.plain')}
      options={[
        { value: 'provider', label: t('dns.up.isp') },
        { value: 'custom', label: t('dns.up.mine') },
      ]}
      bind:value={plain}
      onchange={pickPlain}
    />
    {#if plain === 'custom'}
      <form class="inline" onsubmit={saveServers}>
        <TextField
          class="grow"
          label={t('dns.up.servers')}
          hint={serverError ? undefined : t('dns.up.serversHint')}
          error={serverError}
          placeholder="9.9.9.9, 1.1.1.1"
          mono
          bind:value={servers}
        />
        <Button
          type="submit"
          variant="primary"
          disabled={busy || !serversDirty || !splitList(servers).length}
        >
          {t('dns.save')}
        </Button>
      </form>
    {:else}
      <p class="muted tiny note">{t('dns.up.ispText')}</p>
    {/if}
  {/if}

  {#if failure && !serverError}
    <Banner tone="danger" flat>{failure.message}</Banner>
  {/if}
</Card>

{#if adding}
  <ProviderModal used={up.doh} onclose={() => (adding = false)} onsave={send} />
{/if}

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
    padding: 10px 14px;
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
  .row-head {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .row-actions {
    display: flex;
    gap: 2px;
  }
  .mono {
    font-family: var(--font-mono);
    overflow-wrap: anywhere;
  }
  .muted {
    color: var(--ink-muted);
  }
  .tiny {
    font-size: 12px;
  }
  .note {
    margin: 0;
  }
  .inline {
    display: flex;
    gap: 8px;
    align-items: flex-start;
  }
  .inline :global(.grow) {
    flex: 1;
    min-width: 0;
  }
  .inline > :global(button) {
    margin-top: 22px;
  }
  @media (max-width: 520px) {
    .row {
      flex-wrap: wrap;
    }
    .row-text {
      flex-basis: 100%;
    }
    .inline {
      flex-direction: column;
      align-items: stretch;
    }
    .inline > :global(button) {
      margin-top: 0;
    }
  }
</style>
