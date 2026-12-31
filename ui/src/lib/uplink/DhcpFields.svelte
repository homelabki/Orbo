<!--
  @component
  The settings of a DHCP uplink (#425): an optional VLAN ID and MAC address, or, with a provider's profile,
  what identifies the box the router stands in for, and what to know before.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import SecretField from '../../routes/internet/SecretField.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { providerOf, type DhcpSettings } from './uplink';

  interface Props {
    value: DhcpSettings;
    onChange: (v: DhcpSettings) => void;
    /** Message of a field (`vlan`, `orange.username`, …), when it has a problem to show. */
    err: (field: string) => string | undefined;
    fieldId?: (field: string) => string;
    /** The router has the password of this Orange login: the field may stay empty. */
    saved?: string;
  }

  let { value, onChange, err, fieldId, saved }: Props = $props();

  const orange = $derived(value.orange);
  const provider = $derived(providerOf(value));
  /** What to know before, besides what is said for every provider. */
  const notes = { orange: [], bouygues: ['renew'], sfr: ['ipv4'] };
  const known = $derived(!!saved && orange?.username.trim() === saved);
  const id = (f: string) => fieldId?.(f);
  // Only as it was at first: emptying the field must not close it.
  const typed = untrack(() => !!value.sfr?.vendorid);

  function setVlan(v: string) {
    const s = v.trim();
    onChange({ ...value, vlan: s === '' ? undefined : /^\d+$/.test(s) ? Number(s) : NaN });
  }
</script>

{#if provider}
  <Banner tone="warning" flat>
    <strong>{t(`uplink.${provider}.experimental`)}</strong>
    <ul>
      {#each ['keep', 'ont', 'tv', ...notes[provider]] as note (note)}
        <li>{t(`uplink.${provider}.${note}`)}</li>
      {/each}
    </ul>
  </Banner>
{/if}
{#if orange}
  <TextField
    label={t('uplink.orange.username')}
    id={id('orange.username')}
    value={orange.username}
    hint={t('uplink.orange.usernameHint')}
    error={err('orange.username')}
    placeholder="fti/"
    autocomplete="off"
    autocapitalize="off"
    spellcheck="false"
    mono
    oninput={(e) => onChange({ ...value, orange: { ...orange, username: e.currentTarget.value } })}
  />
  <SecretField
    label={t('uplink.orange.password')}
    id={id('orange.password')}
    hint={t(known ? 'uplink.orange.passwordSaved' : 'uplink.orange.passwordHint')}
    error={err('orange.password')}
    bind:value={
      () => orange.password ?? '', (password) => onChange({ ...value, orange: { ...orange, password } })
    }
  />
  <TextField
    label={t('uplink.orange.macaddr')}
    id={id('orange.macaddr')}
    value={orange.macaddr}
    hint={t('uplink.orange.macaddrHint')}
    error={err('orange.macaddr')}
    placeholder="xx:xx:xx:xx:xx:xx"
    autocomplete="off"
    spellcheck="false"
    mono
    oninput={(e) => onChange({ ...value, orange: { ...orange, macaddr: e.currentTarget.value } })}
  />
{:else if value.bouygues}
  <TextField
    label={t('uplink.bouygues.macaddr')}
    id={id('bouygues.macaddr')}
    value={value.bouygues.macaddr}
    hint={t('uplink.bouygues.macaddrHint')}
    error={err('bouygues.macaddr')}
    placeholder="xx:xx:xx:xx:xx:xx"
    autocomplete="off"
    spellcheck="false"
    mono
    oninput={(e) => onChange({ ...value, bouygues: { macaddr: e.currentTarget.value } })}
  />
{:else if value.sfr}
  <TextField
    label={t('uplink.sfr.macaddr')}
    id={id('sfr.macaddr')}
    value={value.sfr.macaddr ?? ''}
    hint={t('uplink.sfr.macaddrHint')}
    error={err('sfr.macaddr')}
    placeholder="xx:xx:xx:xx:xx:xx"
    autocomplete="off"
    spellcheck="false"
    mono
    oninput={(e) => onChange({ ...value, sfr: { ...value.sfr, macaddr: e.currentTarget.value } })}
  />
  <details open={typed || !!err('sfr.vendorid')}>
    <summary>{t('uplink.sfr.more')}</summary>
    <TextField
      label={t('uplink.sfr.vendorid')}
      id={id('sfr.vendorid')}
      value={value.sfr.vendorid ?? ''}
      hint={t('uplink.sfr.vendoridHint')}
      error={err('sfr.vendorid')}
      placeholder="neufbox_…"
      autocomplete="off"
      autocapitalize="off"
      spellcheck="false"
      mono
      oninput={(e) => onChange({ ...value, sfr: { ...value.sfr, vendorid: e.currentTarget.value } })}
    />
  </details>
{:else}
  <TextField
    label={t('uplink.vlan')}
    id={id('vlan')}
    inputmode="numeric"
    value={value.vlan === undefined || Number.isNaN(value.vlan) ? '' : String(value.vlan)}
    hint={t('uplink.vlanHint')}
    error={err('vlan')}
    oninput={(e) => setVlan(e.currentTarget.value)}
  />
  <TextField
    label={t('uplink.macaddr')}
    id={id('macaddr')}
    value={value.macaddr ?? ''}
    hint={t('uplink.macaddrHint')}
    error={err('macaddr')}
    placeholder="xx:xx:xx:xx:xx:xx"
    autocomplete="off"
    spellcheck="false"
    mono
    oninput={(e) => onChange({ ...value, macaddr: e.currentTarget.value || undefined })}
  />
{/if}

<style>
  ul {
    margin: 6px 0 0;
    padding-left: 18px;
    list-style: disc;
  }
  summary {
    cursor: pointer;
    font-size: 13px;
    min-height: 24px;
    margin-bottom: 6px;
  }
  @media (max-width: 767px) {
    summary {
      min-height: 44px;
      align-content: center;
    }
  }
</style>
