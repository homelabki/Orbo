<!--
  @component
  Add or edit a port forward (#50): a preset, name, protocol, the port from the internet, the device it goes
  to (picked from the client list, or another address) and its port. A port another forward or the router
  itself already uses is refused with a fix-it message. Save stages one change set in safe apply.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import {
    PRESETS,
    PROTOS,
    addOps,
    conflict,
    conflictText,
    draftOf,
    editOps,
    readForwards,
    removeOps,
    validate,
    type Device,
    type Draft,
    type Forward,
  } from './forwards';
  import { orderBeforeDmz } from './dmz'; // upnp (#51)
  import type { Configs, Zone } from './model';
  import { stage } from './stage';

  interface Props {
    cfg: Configs;
    zones: Zone[];
    devices: Device[];
    /** The forward to edit; absent to add one. */
    forward?: Forward;
    onclose: () => void;
  }
  let { cfg, zones, devices, forward, onclose }: Props = $props();

  const OTHER = '__other';
  const initial: Draft = untrack(() =>
    forward ? draftOf(forward) : { name: '', proto: 'tcp', ext: '', destIp: '', destPort: '', enabled: true },
  );
  let d = $state<Draft>({ ...initial });
  let preset = $state('');
  let pick = $state<string>(
    untrack(() => (!initial.destIp || devices.some((x) => x.ip === initial.destIp) ? initial.destIp : OTHER)),
  );
  let tried = $state(false);
  let busy = $state(false);
  let failure = $state<string | null>(null);

  const deviceOptions = $derived([
    ...(pick === '' ? [{ value: '', label: t('firewall.pf.pickDevice'), disabled: true }] : []),
    ...devices.map((x) => ({ value: x.ip, label: `${x.name} (${x.ip})` })),
    { value: OTHER, label: t('firewall.pf.otherAddress') },
  ]);
  const protoOptions = PROTOS.map((p) => ({ value: p, label: t(`firewall.pf.proto.${p}`) }));
  const presetOptions = [
    { value: '', label: t('firewall.pf.preset.none') },
    ...PRESETS.map((p) => ({ value: p.id, label: t(`firewall.pf.preset.${p.id}`) })),
  ];

  $effect(() => {
    if (pick !== OTHER) d.destIp = pick;
  });

  function applyPreset(id: string) {
    const p = PRESETS.find((x) => x.id === id);
    if (!p) return;
    const named = !d.name.trim() || PRESETS.some((x) => x.name === d.name);
    if (named) d.name = p.name;
    d.proto = p.proto;
    d.ext = p.port;
    d.destPort = '';
  }

  const device = $derived(devices.find((x) => x.ip === d.destIp.trim()));
  const errors = $derived(validate(d, zones));
  const err = (k: string) => (tried && errors[k] ? t(`firewall.pf.err.${errors[k]}`) : undefined);
  const clash = $derived(
    d.enabled && !errors.ext
      ? conflict(
          cfg,
          zones,
          {
            src: forward?.src ?? 'wan',
            protos: d.proto === 'tcpudp' ? ['tcp', 'udp'] : [d.proto],
            ext: d.ext,
          },
          forward?.section,
        )
      : null,
  );
  const ops = $derived.by(() => {
    if (forward) return editOps(cfg, zones, forward, d);
    const add = addOps(cfg, zones, d);
    // upnp (#51): a new forward goes before the DMZ, or the DMZ would take its port.
    const name = add[0]?.op === 'add' ? add[0].name : undefined;
    const order = name
      ? orderBeforeDmz(
          cfg,
          zones,
          readForwards(cfg, zones).map((f) => f.section),
          name,
        )
      : null;
    return order ? [...add, order] : add;
  });

  async function save() {
    tried = true;
    if (Object.keys(errors).length || clash) return;
    busy = true;
    failure = await stage(ops, t('firewall.pf.label', { name: d.name.trim() }));
    busy = false;
    if (!failure) onclose();
  }

  async function remove() {
    if (!forward) return;
    busy = true;
    failure = await stage(removeOps(forward), t('firewall.pf.label', { name: forward.name }));
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={forward ? t('firewall.pf.editTitle', { name: forward.name }) : t('firewall.pf.addTitle')}
  description={t('firewall.pf.dialogText')}
  onClose={onclose}
  {busy}
  width={560}
>
  <form
    class="fields"
    novalidate
    onsubmit={(e) => {
      e.preventDefault();
      void save();
    }}
  >
    {#if !forward}
      <Select
        label={t('firewall.pf.preset')}
        options={presetOptions}
        bind:value={preset}
        onchange={() => applyPreset(preset)}
        disabled={busy}
      />
    {/if}
    <TextField
      label={t('firewall.pf.name')}
      bind:value={d.name}
      error={err('name')}
      maxlength={64}
      autocomplete="off"
      disabled={busy}
    />
    <div class="pair">
      <Select
        label={t('firewall.pf.protocol')}
        options={protoOptions}
        bind:value={d.proto}
        disabled={busy || forward?.proto === null}
        hint={forward?.proto === null ? t('firewall.pf.protoKept') : undefined}
      />
      <TextField
        label={t('firewall.pf.ext')}
        bind:value={d.ext}
        error={err('ext')}
        hint={t('firewall.pf.extHint')}
        inputmode="numeric"
        mono
        autocomplete="off"
        disabled={busy}
      />
    </div>
    <Select
      label={t('firewall.pf.device')}
      options={deviceOptions}
      bind:value={pick}
      error={pick !== OTHER ? err('destIp') : undefined}
      hint={device && !device.fixed ? t('firewall.pf.fixedHint') : undefined}
      disabled={busy}
    />
    {#if pick === OTHER}
      <TextField
        label={t('firewall.pf.address')}
        bind:value={d.destIp}
        error={err('destIp')}
        hint={t('firewall.pf.addressHint')}
        inputmode="decimal"
        mono
        autocomplete="off"
        disabled={busy}
      />
    {/if}
    <TextField
      label={t('firewall.pf.destPort')}
      bind:value={d.destPort}
      error={err('destPort')}
      hint={t('firewall.pf.destPortHint')}
      placeholder={d.ext}
      inputmode="numeric"
      mono
      autocomplete="off"
      disabled={busy}
    />
    <Toggle label={t('firewall.pf.on')} bind:checked={d.enabled} disabled={busy} />
    <button type="submit" hidden aria-hidden="true" tabindex="-1"></button>
  </form>
  {#if clash}
    <Banner tone="danger" title={t('firewall.pf.conflict.title')} flat>{conflictText(clash)}</Banner>
  {/if}
  {#if failure}
    <Banner tone="danger" title={t('firewall.saveFailed')} flat>{failure}</Banner>
  {/if}
  {#snippet footer()}
    {#if forward}
      <Button variant="danger-quiet" class="pf-delete" onclick={remove} disabled={busy}>
        {t('firewall.pf.delete')}
      </Button>
    {/if}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" onclick={save} disabled={busy || !!clash || (!!forward && !ops.length)}>
      {forward ? t('firewall.save') : t('firewall.pf.add')}
    </Button>
  {/snippet}
</Modal>

<style>
  .fields {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .pair {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 180px), 1fr));
    gap: 14px;
  }
  :global(.pf-delete) {
    margin-right: auto;
  }
</style>
