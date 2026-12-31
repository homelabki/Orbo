<!--
  @component
  Casting and printers (#362): let Home find the Chromecast, AirPlay devices and printers of other networks.
  The switch, the networks and "Let Home connect" stage `orbo.mdns` and its firewall sections in safe apply
  (reflector.ts); `orbo.reflector status` says whether avahi runs. Without the package the install card
  takes its place.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Card from '$lib/components/Card.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { href } from '$lib/router.svelte';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import type { Configs, Zone } from './model';
  import { castOps, readCast } from './reflector';
  import { stage } from './stage';

  let { cfg, zones }: { cfg: Configs; zones: Zone[] } = $props();

  const uid = $props.id();
  const status = resource(() => backend.reflector.status(), { poll: 15_000 });

  // Read again after each safe-apply step (avahi starts or stops on apply) and after an install.
  let seen: string | null = null;
  $effect(() => {
    const k = `${apply.step}:${features.installs.reflector?.phase}`;
    untrack(() => {
      if (seen !== null && k !== seen) void status.reload();
      seen = k;
    });
  });

  // The install card names the package and its size from the feature list.
  $effect(() => {
    if (status.data && !status.data.installed) void features.ensure();
  });

  /** As staged. */
  const cur = $derived(readCast(cfg, zones));
  // While it is off, the choices wait here for the switch; each change of the config resets them.
  let picked = $derived(cur.picked);
  let connect = $derived(cur.connect);
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const chosen = $derived(cur.nets.filter((n) => picked.includes(n.id)));
  const linked = $derived(chosen.filter((n) => n.linked));
  const names = (l: { label: string }[]) => l.map((n) => n.label).join(', ');

  async function save(on: boolean, next: { picked: string[]; connect: boolean }) {
    busy = true;
    failure = await stage(castOps(cfg, zones, { on, ...next }), t('firewall.cast.label'));
    busy = false;
    return !failure;
  }

  async function toggle(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    if (!(await save(input.checked, { picked, connect }))) input.checked = cur.on;
  }

  async function pick(id: string, e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const before = picked;
    picked = input.checked ? [...picked, id] : picked.filter((x) => x !== id);
    if (cur.on && !(await save(true, { picked, connect }))) picked = before;
  }

  async function allow(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const before = connect;
    connect = input.checked;
    if (cur.on && !(await save(true, { picked, connect }))) connect = before;
  }
</script>

<div id="casting" class="anchor" tabindex="-1">
  {#if !status.data && status.status === 'loading'}
    <LoadingSkeleton shape="card" what={t('firewall.cast.title')} />
  {:else if status.data && !status.data.installed && !cur.on}
    <InstallCard feature="reflector" />
  {:else}
    <Card
      title={t('firewall.cast.title')}
      meta={cur.on ? t('firewall.cast.on', { networks: names(chosen) }) : t('firewall.cast.off')}
    >
      <Toggle
        label={t('firewall.cast.toggle')}
        description={t('firewall.cast.toggleText')}
        checked={cur.on}
        disabled={busy || (!cur.on && !chosen.length)}
        onchange={toggle}
      />
      {#if status.error && !status.data}
        <Banner tone="warning" flat>{t('firewall.cast.unknown')}</Banner>
      {:else if cur.on && status.data && !status.data.installed}
        <Banner tone="warning" flat>{t('firewall.cast.missing')}</Banner>
        <InstallCard feature="reflector" />
      {:else if cur.on && status.data?.enabled && !status.data.running}
        <Banner tone="warning" flat>{t('firewall.cast.notRunning')}</Banner>
      {/if}
      {#if cur.nets.length}
        <fieldset disabled={busy}>
          <legend>{t('firewall.cast.networks')}</legend>
          <div class="nets">
            {#each cur.nets as n (n.id)}
              {const on = $derived(picked.includes(n.id))}
              <label class="check">
                <input
                  type="checkbox"
                  checked={on}
                  disabled={cur.on && on && chosen.length === 1}
                  aria-describedby={n.zone.role === 'guest' && on ? `${uid}-guest` : undefined}
                  onchange={(e) => pick(n.id, e)}
                />
                <span>{n.label}</span>
              </label>
            {/each}
          </div>
        </fieldset>
        {#if chosen.some((n) => n.zone.role === 'guest')}
          <p class="muted small" id="{uid}-guest">{t('firewall.cast.guestWarning')}</p>
        {/if}
        {#if chosen.length > linked.length}
          <Toggle
            label={t('firewall.cast.connect')}
            description={t('firewall.cast.connectText')}
            checked={connect}
            disabled={busy}
            onchange={allow}
          />
        {/if}
        {#if linked.length}
          <p class="muted small">{t('firewall.cast.linked', { networks: names(linked) })}</p>
        {/if}
      {:else}
        <p class="muted small">
          {t('firewall.cast.single')} <a href={href('/lan')}>{t('firewall.cast.lan')}</a>
        </p>
      {/if}
      {#if failure}
        <Banner tone="danger" title={t('firewall.saveFailed')} flat>{failure}</Banner>
      {/if}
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
  .small a {
    color: var(--accent);
    text-decoration: underline;
  }
  fieldset {
    border: 0;
    margin: 0;
    padding: 0;
    min-width: 0;
  }
  legend {
    padding: 0;
    font-size: 13px;
    font-weight: 600;
  }
  .nets {
    display: flex;
    flex-wrap: wrap;
    gap: 4px 20px;
  }
  .check {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    min-height: var(--touch-target);
    font-size: 14px;
    cursor: pointer;
  }
  .check input {
    width: 18px;
    height: 18px;
    accent-color: var(--accent);
  }
</style>
