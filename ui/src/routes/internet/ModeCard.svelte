<!--
  @component
  router mode (#290): the router's mode (router, repeater, bridge, satellite, access point, switch), each with what it does and
  what it needs. Picking another mode starts the existing flow (`modeStep`): join a Wi-Fi network, bridge
  mode on or off, an Internet port on the LAN screen, or the setup wizard for a satellite. Nothing changes
  until that flow stages it into safe apply.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import type { IconName } from '$lib/icons';
  import { features } from '$lib/states/features.svelte';
  import { MODES, modeOf, modeStep, type ModeStep, type RouterMode } from './mode';
  import type { Configs } from './ops';

  interface Props {
    cfg: Configs;
    onpick: (step: ModeStep, mode: RouterMode) => void;
  }

  let { cfg, onpick }: Props = $props();

  const uid = $props.id();
  const ICON: Record<RouterMode, IconName> = {
    router: 'internet',
    repeater: 'wifi',
    bridge: 'lan',
    satellite: 'mesh',
    ap: 'lan', // #345
    switch: 'topology', // #401
  };
  const current = $derived(modeOf(cfg));
  const relayd = $derived(features.get('relayd')?.installed);

  function needs(m: RouterMode, step: ModeStep): string {
    if (step.kind === 'blocked') return t('internet.mode.blocked.main');
    if (m === 'bridge') return t(relayd ? 'internet.mode.needs.bridgeRelayd' : 'internet.mode.needs.bridge');
    return t(`internet.mode.needs.${m}`);
  }
</script>

<Card title={t('internet.mode.title')}>
  <p class="lead">{t('internet.mode.lead')}</p>
  <div class="modes" role="list">
    {#each MODES as m (m)}
      {const step = $derived(modeStep(cfg, m))}
      {const on = $derived(m === current)}
      {const off = $derived(step.kind === 'blocked')}
      <div role="listitem">
        <button
          type="button"
          class={['mode', on && 'on']}
          aria-current={on ? 'true' : undefined}
          aria-disabled={off || undefined}
          aria-describedby="{uid}-{m} {uid}-{m}-n"
          onclick={() => on || off || onpick(step, m)}
        >
          <span class={['ico', off && 'muted-ico']}><Icon name={ICON[m]} size={20} /></span>
          <span class="text">
            <strong>{t(`internet.mode.${m}`)}</strong>
            <span id="{uid}-{m}" class="hint">{t(`internet.mode.${m}Hint`)}</span>
            {#if !on}<span id="{uid}-{m}-n" class="needs">{needs(m, step)}</span>{/if}
          </span>
          {#if on}
            <Badge tone="success">{t('internet.mode.current')}</Badge>
          {:else if !off}
            <Icon name="chevron-right" size={18} />
          {/if}
        </button>
      </div>
    {/each}
  </div>
</Card>

<style>
  .lead {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .modes {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(240px, 1fr));
    gap: 10px;
  }
  .mode {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    height: 100%;
    min-height: 44px;
    padding: 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    font: inherit;
    color: var(--ink);
    text-align: left;
    cursor: pointer;
  }
  .mode:hover:not([aria-disabled]):not(.on) {
    background: var(--surface-sunken);
  }
  .mode.on {
    border-color: var(--accent);
    box-shadow: 0 0 0 1px var(--accent);
    background: var(--accent-tint);
    cursor: default;
  }
  .mode[aria-disabled] {
    cursor: default;
  }
  .mode[aria-disabled] strong {
    color: var(--ink-muted);
  }
  .ico {
    width: 40px;
    height: 40px;
    border-radius: 12px;
    display: flex;
    align-items: center;
    justify-content: center;
    background: var(--accent-tint);
    color: var(--accent-ink);
    flex-shrink: 0;
  }
  .ico.muted-ico {
    background: var(--surface-sunken);
    color: var(--ink-muted);
  }
  .text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .hint,
  .needs {
    font-size: 13px;
    color: var(--ink-muted);
  }
  .needs {
    font-size: 12px;
  }
</style>
