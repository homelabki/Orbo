<!--
  @component
  Cable health (#393), under the ports: a link slower than usual, receive errors, a network loop, each with what
  to do; and the usual speed learned for each port, which can be reset.
-->
<script lang="ts">
  import { backend, type PortInfo } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { linkSpeed } from '$lib/units';
  import { issuesOf } from './cables';

  let { ports }: { ports: PortInfo[] } = $props();

  const health = resource(() => backend.ports.health(), { poll: 30_000 });
  const issues = $derived(health.data ? issuesOf(health.data, ports) : []);
  const usual = $derived(new Map(health.data?.ports.map((p) => [p.device, p.usual])));
  // Not the empty ports nothing is known about: most of a 52-port switch.
  const listed = $derived(ports.filter((p) => p.carrier || usual.get(p.device)));
  let busy = $state(false);
  let failure = $state('');

  async function reset(device: string, what: 'speed' | 'errors') {
    busy = true;
    const r = await backend.ports.resetHealth(device, what);
    failure = r.ok ? '' : `${describeError(r.error).reason} ${describeError(r.error).fix}`;
    await health.reload();
    busy = false;
  }
</script>

{#if health.data}
  <Card title={t('lan.cables.title')}>
    <div class="stack">
      {#each issues as i (i.id)}
        {#snippet actions()}
          {#if i.reset}
            {const r = $derived(i.reset)}
            <Button size="sm" disabled={busy} onclick={() => reset(r.device, r.what)}>{r.label}</Button>
          {/if}
        {/snippet}
        <Banner tone={i.tone} title={i.title} {actions}>{i.text}</Banner>
      {:else}
        <p class="muted">{t(health.data.checked ? 'lan.cables.ok' : 'lan.cables.waiting')}</p>
      {/each}
      {#if failure}
        <Banner tone="danger" title={t('lan.cables.failed')}>{failure}</Banner>
      {/if}
      <details>
        <summary>{t('lan.cables.usual')}</summary>
        <p class="muted">{t('lan.cables.usual.text')}</p>
        <ul>
          {#each listed as p (p.device)}
            {const u = $derived(usual.get(p.device))}
            <li>
              <strong>{t('ports.port', { label: p.label })}</strong>
              <span class="muted">
                {u ? t('lan.cables.usual.speed', { speed: linkSpeed(u) }) : t('lan.cables.usual.unknown')}
              </span>
              {#if u && linkSpeed(p.speed) && p.speed !== u}
                <Button
                  size="sm"
                  variant="ghost"
                  disabled={busy}
                  aria-label={t('lan.cables.usual.setPort', { label: p.label, speed: linkSpeed(p.speed) })}
                  onclick={() => reset(p.device, 'speed')}
                >
                  {t('lan.cables.usual.set', { speed: linkSpeed(p.speed) })}
                </Button>
              {:else if u && !p.carrier}
                <Button
                  size="sm"
                  variant="ghost"
                  disabled={busy}
                  aria-label={t('lan.cables.usual.forgetPort', { label: p.label })}
                  onclick={() => reset(p.device, 'speed')}
                >
                  {t('lan.cables.usual.forget')}
                </Button>
              {/if}
            </li>
          {/each}
        </ul>
      </details>
    </div>
  </Card>
{/if}

<style>
  .stack {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .muted {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
  summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
  }
  details p {
    margin-top: 8px;
  }
  ul {
    margin: 8px 0 0;
    padding: 0;
    list-style: none;
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(min(100%, 280px), 1fr));
    gap: 4px 24px;
  }
  li {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 10px;
    min-height: 32px;
    font-size: 13px;
  }
  @media (pointer: coarse) {
    summary {
      line-height: var(--touch-target);
    }
  }
</style>
