<!--
  @component
  Edit a wired uplink (name, DHCP / PPPoE / static), switch one to a PPPoE line, or use a 4G modem as an
  uplink (instead of a wired one, or as a new second uplink). Stages one labelled change set.
-->
<script lang="ts">
  import type { ModemInfo, UplinkId, UplinkProto, WanOverview } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { protoLabel, uplinkName } from './format';
  import {
    build,
    dualOps,
    readUplink,
    uplinkErrors,
    uplinkOps,
    withUplink,
    WIRED,
    type Configs,
    type DualSettings,
    type UplinkSettings,
  } from './ops';
  import SecretField from './SecretField.svelte';
  import { fieldError, stage } from './stage';

  interface Props {
    /** `edit` an uplink, set one up as a `pppoe` line, or add a 4G `modem`. */
    mode: 'edit' | 'pppoe' | 'modem';
    /** The uplink to edit (`edit`). */
    target?: UplinkId;
    cfg: Configs;
    overview: WanOverview;
    dual: DualSettings | null;
    onclose: () => void;
  }

  let { mode, target, cfg, overview, dual, onclose }: Props = $props();

  const configured = (id: UplinkId) => !!cfg.network?.[id];
  // Where the new settings go. 4G can also become a new second uplink.
  const targets = $derived.by((): { value: UplinkId; label: string }[] => {
    const wired = WIRED.filter(configured).map((id) => ({
      value: id,
      label:
        mode === 'edit'
          ? uplinkName(id, cfg, overview)
          : t('internet.form.instead', { name: uplinkName(id, cfg, overview) }),
    }));
    if (mode === 'modem' && !configured('wan2'))
      wired.unshift({ value: 'wan2', label: t('internet.form.asNew') });
    return wired;
  });

  // The dialog is opened afresh each time: read the props once for the initial values.
  function initial() {
    const id = target ?? (mode === 'modem' && !configured('wan2') ? 'wan2' : 'wan');
    const start = readUplink(cfg, id);
    const proto: UplinkProto = mode === 'pppoe' ? 'pppoe' : mode === 'modem' ? 'modem' : start.proto;
    return { id, start, proto, name: mode === 'edit' ? start.name : '', modem: overview.modems[0]?.device };
  }
  const init = initial();
  const start = init.start;
  const isModem = start.proto === 'modem';
  const modems: ModemInfo[] = $derived(overview.modems);

  let id = $state<UplinkId>(init.id);
  let name = $state(init.name);
  let proto = $state<UplinkProto>(init.proto);
  let username = $state(start.pppoe?.username ?? start.modem?.username ?? '');
  let password = $state(start.pppoe?.password ?? start.modem?.password ?? '');
  let vlan = $state(start.pppoe?.vlan ? String(start.pppoe.vlan) : '');
  let address = $state(start.static?.address ?? '');
  let mask = $state(String(start.static?.mask ?? 24));
  let gateway = $state(start.static?.gateway ?? '');
  let dns = $state(start.static?.dns.join(', ') ?? '');
  let device = $state(start.modem?.device ?? init.modem ?? '');
  let apn = $state(start.modem?.apn ?? '');
  let pin = $state(start.modem?.pin ?? '');

  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const protos = $derived(
    (isModem && mode === 'edit'
      ? (['modem'] as UplinkProto[])
      : (['dhcp', 'pppoe', 'static'] as UplinkProto[])
    ).map((p) => ({ value: p, label: protoLabel(p) })),
  );
  const modem = $derived(modems.find((m) => m.device === device));

  const title = $derived(
    mode === 'pppoe'
      ? t('internet.add.pppoe')
      : mode === 'modem'
        ? t('internet.add.modem')
        : t('internet.editName', { name: uplinkName(id, cfg, overview) }),
  );

  const words = (s: string) => s.split(/[\s,]+/).filter(Boolean);

  function settings(): UplinkSettings {
    const u: UplinkSettings = { name: name.trim(), proto };
    if (proto === 'pppoe')
      u.pppoe = { username: username.trim(), password, ...(vlan ? { vlan: Number(vlan) } : {}) };
    if (proto === 'static')
      u.static = { address: address.trim(), mask: Number(mask), gateway: gateway.trim(), dns: words(dns) };
    if (proto === 'modem')
      u.modem = {
        device,
        apn: apn.trim(),
        ...(pin ? { pin: pin.trim() } : {}),
        ...(username ? { username: username.trim() } : {}),
        ...(password ? { password } : {}),
      };
    return u;
  }

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const u = settings();
    errors = uplinkErrors(u);
    if (Object.keys(errors).length) {
      // Focus the first field with an error.
      queueMicrotask(() =>
        document.querySelector<HTMLElement>('.uplink-form [aria-invalid="true"]')?.focus(),
      );
      return;
    }
    const isNew = !configured(id);
    const ops = build(cfg, (o) => {
      uplinkOps(o, id, u);
      if (isNew) {
        const d = withUplink(cfg, dual, id);
        if (d) dualOps(o, d);
      }
    });
    busy = true;
    failure = await stage(ops, t('internet.label.uplink', { name: u.name || uplinkName(id, cfg, overview) }));
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal open {title} onClose={onclose} {busy} width={520}>
  <form class="uplink-form" id="uplink-form" onsubmit={save} novalidate>
    {#if mode !== 'edit'}
      <p class="lead">{t(mode === 'pppoe' ? 'internet.add.pppoeText' : 'internet.add.modemText')}</p>
      {#if targets.length > 1}
        <Select label={t('internet.form.target')} options={targets} bind:value={id} />
      {/if}
    {/if}
    <TextField
      label={t('internet.form.name')}
      bind:value={name}
      hint={t('internet.form.nameHint')}
      error={fieldError(errors.name)}
      maxlength={32}
      placeholder={uplinkName(id)}
    />
    {#if mode === 'edit' && protos.length > 1}
      <Select label={t('internet.form.proto')} options={protos} bind:value={proto} />
    {/if}

    {#if proto === 'pppoe'}
      <TextField
        label={t('internet.form.username')}
        bind:value={username}
        error={fieldError(errors['pppoe.username'])}
        autocomplete="off"
        spellcheck="false"
      />
      <SecretField
        label={t('internet.form.password')}
        bind:value={password}
        error={fieldError(errors['pppoe.password'])}
      />
      <TextField
        label={t('internet.form.vlan')}
        bind:value={vlan}
        hint={t('internet.form.vlanHint')}
        error={fieldError(errors['pppoe.vlan'])}
        inputmode="numeric"
      />
    {:else if proto === 'static'}
      <div class="pair">
        <TextField
          label={t('internet.form.address')}
          bind:value={address}
          error={fieldError(errors['static.address'])}
          inputmode="decimal"
          mono
        />
        <TextField
          label={t('internet.form.mask')}
          bind:value={mask}
          error={fieldError(errors['static.mask'])}
          inputmode="numeric"
        />
      </div>
      <TextField
        label={t('internet.form.gateway')}
        bind:value={gateway}
        error={fieldError(errors['static.gateway'])}
        inputmode="decimal"
        mono
      />
      <TextField
        label={t('internet.form.dns')}
        bind:value={dns}
        hint={t('internet.form.dnsHint')}
        error={fieldError(errors['static.dns'])}
        mono
      />
    {:else if proto === 'modem'}
      {#if modems.length > 1}
        <Select
          label={t('internet.form.modem')}
          options={modems.map((m) => ({ value: m.device, label: m.model ?? m.device }))}
          bind:value={device}
        />
      {:else if modem}
        <p class="lead">{t('internet.form.modemFound', { model: modem.model ?? modem.device })}</p>
      {/if}
      <TextField
        label={t('internet.form.apn')}
        bind:value={apn}
        hint={t('internet.form.apnHint')}
        error={fieldError(errors['modem.apn'] ?? errors['modem.device'])}
        spellcheck="false"
      />
      {#if modem?.pin_required || pin}
        <SecretField
          label={t('internet.form.pin')}
          bind:value={pin}
          error={fieldError(errors['modem.pin'])}
        />
      {/if}
      <TextField
        label={t('internet.form.usernameOptional')}
        bind:value={username}
        autocomplete="off"
        spellcheck="false"
      />
      <SecretField label={t('internet.form.passwordOptional')} bind:value={password} />
    {:else}
      <p class="lead">{t('internet.form.dhcpText')}</p>
    {/if}

    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="uplink-form" disabled={busy}>{t('internet.stage')}</Button>
  {/snippet}
</Modal>

<style>
  form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .lead {
    margin: 0;
    color: var(--ink-muted);
  }
  .pair {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 96px;
    gap: 12px;
  }
</style>
