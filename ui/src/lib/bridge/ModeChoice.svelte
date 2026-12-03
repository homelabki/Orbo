<!--
  @component
  bridge mode (#232): how the Wi-Fi uplink serves the Ethernet ports. Repeater: the router's own network,
  DHCP and NAT. Bridge: relayd relays the Wi-Fi to the LAN ports, so wired devices get addresses from the
  box. Bridge lists its limitations and shows the relayd InstallCard (install space check) while missing.
-->
<script lang="ts">
  import { t } from '$i18n';
  import { features as globalFeatures, type FeatureStore } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import { LIMITS, type UplinkMode } from './bridge';

  interface Props {
    value: UplinkMode;
    onChange: (m: UplinkMode) => void;
    /** The network the devices join, in the texts. */
    ssid?: string;
    /** false: only what Bridge does (the switch is elsewhere). */
    choices?: boolean;
    store?: FeatureStore;
  }

  let { value, onChange, ssid, choices = true, store = globalFeatures }: Props = $props();

  $effect(() => {
    void store.ensure();
  });
  const missing = $derived(store.get('relayd')?.installed === false);
  const box = $derived(ssid || t('bridge.theBox'));
</script>

<div class="choice">
  {#if choices}
    <span role="radiogroup" aria-label={t('bridge.choice')}>
      {#each ['repeater', 'bridge'] as const as m (m)}
        <label>
          <input type="radio" name="bridge-mode" checked={value === m} onchange={() => onChange(m)} />
          {t(`bridge.${m}.title`)}
        </label>
      {/each}
    </span>
  {/if}
  <p>{t(`bridge.${value}.text`, { box })}</p>
  {#if value === 'bridge'}
    <ul>
      {#each LIMITS as k (k)}
        <li>{t(`bridge.limit.${k}`)}</li>
      {/each}
    </ul>
    {#if missing}
      <InstallCard feature="relayd" {store} />
    {/if}
  {/if}
</div>

<style>
  .choice {
    display: flex;
    flex-direction: column;
    gap: 8px;
    font-size: 13px;
    color: var(--ink-muted);
  }
  p,
  ul {
    margin: 0;
  }
  label {
    margin-right: 16px;
    color: var(--ink);
    font-weight: 600;
  }
</style>
