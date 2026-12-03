<!--
  @component
  bridge mode (#232): how the Wi-Fi uplink serves the Ethernet ports. Repeater: the router keeps its own
  network and DHCP and shares the Wi-Fi with NAT. Bridge: relayd relays the Wi-Fi to the LAN ports, so
  wired devices get addresses from the box and are on its network. Bridge needs relayd: the InstallCard
  shows (with the install space check) while it is missing. The limitations are listed when Bridge is picked.
-->
<script lang="ts">
  import { t } from '$i18n';
  import { features as globalFeatures, type FeatureStore } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import { LIMITS, type UplinkMode } from './bridge';

  interface Props {
    value: UplinkMode;
    onChange: (m: UplinkMode) => void;
    /** Shown in Bridge's text: the network the devices join. */
    ssid?: string;
    /** false: only what Bridge does, its limitations and the relayd install (the switch is elsewhere). */
    choices?: boolean;
    store?: FeatureStore;
  }

  let { value, onChange, ssid, choices = true, store = globalFeatures }: Props = $props();

  const uid = $props.id();
  $effect(() => {
    void store.ensure();
  });
  const missing = $derived(store.get('relayd')?.installed === false);
  const box = $derived(ssid || t('bridge.theBox'));
</script>

<fieldset class="choice">
  {#if choices}
    <legend class="legend">{t('bridge.choice')}</legend>
    <div class="list">
      {#each ['repeater', 'bridge'] as const as m (m)}
        <label class={['opt', value === m && 'on']}>
          <input
            type="radio"
            name="{uid}-mode"
            value={m}
            checked={value === m}
            onchange={() => onChange(m)}
          />
          <span class="text">
            <strong>{t(`bridge.${m}.title`)}</strong>
            <span class="muted small">{t(`bridge.${m}.text`, { box })}</span>
          </span>
        </label>
      {/each}
    </div>
  {/if}
  {#if value === 'bridge'}
    <div class="about">
      <p class="small">{t('bridge.how', { box })}</p>
      <p class="small strong">{t('bridge.limits')}</p>
      <ul class="small">
        {#each LIMITS as k (k)}
          <li>{t(`bridge.limit.${k}`)}</li>
        {/each}
      </ul>
    </div>
    {#if missing}
      <InstallCard
        feature="relayd"
        {store}
        learnMore="https://openwrt.org/docs/guide-user/network/wifi/relay_configuration"
      />
    {/if}
  {/if}
</fieldset>

<style>
  .choice {
    margin: 0;
    padding: 0;
    border: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
    min-width: 0;
  }
  .legend {
    padding: 0;
    font-size: 13px;
    font-weight: 600;
  }
  .list {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .opt {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 44px;
    padding: 10px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    cursor: pointer;
  }
  .opt:hover {
    background: var(--surface-sunken);
  }
  .opt.on {
    border-color: var(--accent);
    box-shadow: 0 0 0 1px var(--accent);
  }
  .opt input {
    width: 18px;
    height: 18px;
    margin: 0;
    accent-color: var(--accent);
    flex-shrink: 0;
  }
  .text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    overflow-wrap: anywhere;
  }
  .about {
    padding: 12px 14px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
  }
  .about p {
    margin: 0 0 6px;
  }
  .about ul {
    margin: 0;
    padding-left: 18px;
    color: var(--ink-muted);
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  .strong {
    font-weight: 600;
  }
</style>
