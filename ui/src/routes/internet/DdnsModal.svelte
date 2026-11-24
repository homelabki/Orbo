<!--
  @component
  Set up or change the Dynamic DNS service: provider, host name, account and which uplink's address to publish.
-->
<script lang="ts">
  import type { UciConfig, WanOverview } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { uplinkName } from './format';
  import {
    build,
    DDNS_PROVIDERS,
    ddnsErrors,
    ddnsOps,
    needsUser,
    readDdns,
    type Configs,
    type DdnsSettings,
  } from './ops';
  import SecretField from './SecretField.svelte';
  import { fieldError, stage } from './stage';

  interface Props {
    ddns: UciConfig;
    cfg: Configs;
    overview: WanOverview;
    onclose: () => void;
  }

  let { ddns, cfg, overview, onclose }: Props = $props();

  // svelte-ignore state_referenced_locally
  const current = readDdns(ddns);
  let enabled = $state(current?.enabled ?? true);
  let provider = $state(current?.provider || DDNS_PROVIDERS[0]);
  let hostname = $state(current?.hostname ?? '');
  let username = $state(current?.username === 'NA' ? '' : (current?.username ?? ''));
  let password = $state(current?.password ?? '');
  let iface = $state(current?.interface ?? 'wan');
  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const label = (p: string) => {
    const k = `internet.ddns.provider.${p}`;
    return t(k) === k ? p : t(k);
  };
  const providers = $derived.by(() => {
    const list: string[] = [...DDNS_PROVIDERS];
    if (current?.provider && !list.includes(current.provider)) list.push(current.provider);
    return list.map((p) => ({ value: p, label: label(p) }));
  });
  const uplinks = $derived(
    overview.uplinks.map((u) => ({
      value: u.interface as string,
      label: uplinkName(u.interface, cfg, overview),
    })),
  );

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const d: DdnsSettings = {
      section: current?.section ?? 'orbo',
      enabled,
      provider,
      hostname: hostname.trim().toLowerCase(),
      username: username.trim(),
      password: password.trim(),
      interface: iface,
    };
    errors = ddnsErrors(d);
    if (Object.keys(errors).length) return;
    busy = true;
    failure = await stage(
      build({ ddns }, (o) => ddnsOps(o, d)),
      t('internet.label.ddns'),
    );
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={t('internet.ddns.title')}
  description={t('internet.ddns.lead')}
  onClose={onclose}
  {busy}
  width={520}
>
  <form id="ddns-form" class="form" onsubmit={save} novalidate>
    <Toggle
      label={t('internet.ddns.enabled')}
      description={t('internet.ddns.enabledText')}
      bind:checked={enabled}
    />
    <Select label={t('internet.ddns.provider')} options={providers} bind:value={provider} />
    <TextField
      label={t('internet.ddns.hostname')}
      bind:value={hostname}
      hint={t('internet.ddns.hostnameHint')}
      error={fieldError(errors.hostname)}
      placeholder="orbo-home.duckdns.org"
      autocomplete="off"
      spellcheck="false"
      mono
    />
    {#if needsUser(provider)}
      <TextField
        label={t('internet.ddns.username')}
        bind:value={username}
        error={fieldError(errors.username)}
        autocomplete="off"
        spellcheck="false"
      />
    {/if}
    <SecretField label={t('internet.ddns.token')} bind:value={password} error={fieldError(errors.password)} />
    {#if uplinks.length > 1}
      <Select label={t('internet.ddns.interface')} options={uplinks} bind:value={iface} />
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="ddns-form" disabled={busy}>{t('internet.stage')}</Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
</style>
