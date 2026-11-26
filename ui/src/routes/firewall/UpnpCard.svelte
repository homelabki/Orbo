<!--
  @component
  UPnP (#51): let devices open ports by themselves (miniupnpd), the ports they opened, and Clear mappings.
  The switch stages `upnpd.<section>.enabled` in safe apply; the mappings come from `orbo.upnp status`
  (what miniupnpd does now, polled). Without miniupnpd the install card takes its place.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import type { Device } from './forwards';
  import { sectionsOf, type Configs } from './model';
  import { stage } from './stage';

  let { cfg, devices }: { cfg: Configs; devices: Device[] } = $props();

  const status = resource(() => backend.upnp.status(), { poll: 15_000 });

  // Read again after each safe-apply step (miniupnpd starts or stops on apply) and after an install.
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.last?.outcome}@${s?.last?.at}:${features.installs.upnp?.phase}`;
    untrack(() => {
      if (seen !== null && k !== seen) void status.reload();
      seen = k;
    });
  });

  // The install card names the package and its size from the feature list.
  $effect(() => {
    if (status.data && !status.data.installed) void features.ensure();
  });

  /** The `upnpd` section (named `config` by the package), as staged. */
  const section = $derived(sectionsOf(cfg.upnpd, 'upnpd')[0]);
  const on = $derived(section?.enabled === '1');
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const mappings = $derived(status.data?.running ? status.data.mappings : []);
  const nameOf = (ip: string, description: string) =>
    devices.find((d) => d.ip === ip)?.name ?? (description || t('firewall.pf.unknownDevice'));
  const meta = $derived(
    !on
      ? t('firewall.upnp.metaOff')
      : mappings.length === 1
        ? t('firewall.upnp.metaOne')
        : t('firewall.upnp.meta', { count: mappings.length }),
  );

  async function toggle(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    if (!section) return;
    busy = true;
    failure = await stage(
      [
        {
          op: 'set',
          config: 'upnpd',
          section: section['.name'],
          values: { enabled: input.checked ? '1' : '0' },
        },
      ],
      t('firewall.upnp.label'),
    );
    busy = false;
    if (failure) input.checked = on;
  }

  async function clear() {
    busy = true;
    failure = null;
    const r = await backend.upnp.clear();
    busy = false;
    if (!r.ok) {
      const d = describeError(r.error);
      failure = `${d.reason} ${d.fix}`;
      return;
    }
    toast({ title: t('firewall.upnp.cleared'), tone: 'success' });
    await status.reload();
  }
</script>

<div id="upnp" class="anchor" tabindex="-1">
  {#if !status.data && status.status === 'loading'}
    <LoadingSkeleton shape="card" what={t('firewall.upnp.title')} />
  {:else if status.data && !status.data.installed}
    <InstallCard feature="upnp" />
  {:else}
    <Card title={t('firewall.upnp.title')} {meta}>
      <Toggle
        label={t('firewall.upnp.toggle')}
        description={t('firewall.upnp.toggleText')}
        checked={on}
        disabled={busy || !section}
        onchange={toggle}
      />
      {#if status.error && !status.data}
        <Banner tone="warning" flat>{t('firewall.upnp.unknown')}</Banner>
      {:else if on && status.data && !status.data.running && status.data.enabled}
        <Banner tone="warning" flat>{t('firewall.upnp.notRunning')}</Banner>
      {/if}
      {#if on}
        {#if mappings.length}
          <ul class="maps" aria-label={t('firewall.upnp.list')}>
            {#each mappings as m (`${m.proto}:${m.ext_port}`)}
              <li>
                <Badge tone="neutral" dot={false}>{m.proto}</Badge>
                <strong class="num">{t('firewall.pf.port', { port: m.ext_port })}</strong>
                <span class="muted">{t('firewall.upnp.to')}</span>
                <span class="who">{nameOf(m.ip, m.description)}</span>
                <span class="mono muted addr">{m.ip}:{m.port}</span>
              </li>
            {/each}
          </ul>
        {:else}
          <p class="muted small">{t('firewall.upnp.none')}</p>
        {/if}
      {/if}
      {#if failure}
        <Banner tone="danger" title={t('firewall.saveFailed')} flat>{failure}</Banner>
      {/if}
      <div class="row">
        <Button size="sm" icon="refresh" onclick={clear} disabled={busy || !mappings.length}>
          {t('firewall.upnp.clear')}
        </Button>
        <span class="muted tiny">{t('firewall.upnp.clearText')}</span>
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
  .anchor > :global(*) {
    flex: 1;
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
  }
  .maps {
    list-style: none;
    margin: 0;
    padding: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .maps li {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 10px;
    padding: 9px 12px;
    border-bottom: 1px solid var(--border);
    font-size: 13px;
  }
  .maps li:last-child {
    border-bottom: 0;
  }
  .who {
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .addr {
    margin-left: auto;
  }
  .row {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 12px;
    margin-top: auto;
  }
</style>
