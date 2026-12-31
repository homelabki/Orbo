<!--
  @component
  The settings of a DHCP uplink (#425): an optional VLAN ID and MAC address, or, with the Orange (France) profile,
  the login, password and MAC address of the Livebox it stands in for, and what to know before.
-->
<script lang="ts">
  import type { WizardUplink } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import SecretField from '../../routes/internet/SecretField.svelte';
  import TextField from '$lib/components/TextField.svelte';

  type Settings = Pick<WizardUplink, 'vlan' | 'macaddr' | 'orange'>;

  interface Props {
    value: Settings;
    onChange: (v: Settings) => void;
    /** Message of a field (`vlan`, `orange.username`, …), when it has a problem to show. */
    err: (field: string) => string | undefined;
    fieldId?: (field: string) => string;
    /** The router has the password of this Orange login: the field may stay empty. */
    saved?: string;
  }

  let { value, onChange, err, fieldId, saved }: Props = $props();

  const orange = $derived(value.orange);
  const known = $derived(!!saved && orange?.username.trim() === saved);
  const id = (f: string) => fieldId?.(f);

  function setVlan(v: string) {
    const s = v.trim();
    onChange({ ...value, vlan: s === '' ? undefined : /^\d+$/.test(s) ? Number(s) : NaN });
  }
</script>

{#if orange}
  <Banner tone="warning" flat>
    <strong>{t('uplink.orange.experimental')}</strong>
    <ul>
      <li>{t('uplink.orange.keep')}</li>
      <li>{t('uplink.orange.ont')}</li>
      <li>{t('uplink.orange.tv')}</li>
    </ul>
  </Banner>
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
</style>
