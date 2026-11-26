<!--
  @component
  Add or change a fixed address (DHCP static lease): device name, MAC address and the address it always gets.
  Known devices (current leases) can be picked to fill the MAC and name.
-->
<script lang="ts">
  import type { DhcpLease } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { stage } from '../internet/stage';
  import { leaseErrors, leaseOps, type Configs, type Errors, type Lease, type Network } from './model';

  interface Props {
    cfg: Configs;
    networks: Network[];
    leases: Lease[];
    /** The lease to change; absent to add one. */
    lease?: Lease;
    known: DhcpLease[];
    onclose: () => void;
  }

  let { cfg, networks, leases, lease, known, onclose }: Props = $props();

  // svelte-ignore state_referenced_locally
  let name = $state(lease?.name ?? '');
  // svelte-ignore state_referenced_locally
  let mac = $state(lease?.mac ?? '');
  // svelte-ignore state_referenced_locally
  let ip = $state(lease?.ip ?? '');
  let pick = $state('');
  let errors = $state<Errors>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const others = $derived(leases.filter((l) => l.section !== lease?.section));
  const devices = $derived([
    { value: '', label: t('lan.lease.pickNone') },
    ...known
      .filter((k) => k.ipaddr && !others.some((l) => l.mac === k.macaddr.toUpperCase()))
      .map((k) => ({
        value: k.macaddr,
        label: `${k.hostname || k.macaddr.toUpperCase()} · ${k.ipaddr}`,
      })),
  ]);
  const err = (f: string) => {
    const e = errors[f];
    return e ? t(`lan.error.${e.code}`, e.params) : undefined;
  };

  function fill() {
    const k = known.find((x) => x.macaddr === pick);
    if (!k) return;
    mac = k.macaddr.toUpperCase();
    ip = k.ipaddr ?? ip;
    if (!name && k.hostname) name = k.hostname.replace(/[^A-Za-z0-9-]/g, '-').slice(0, 63);
  }

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const v = { name: name.trim(), mac: mac.trim().toUpperCase(), ip: ip.trim() };
    errors = leaseErrors(v, networks, others);
    if (Object.keys(errors).length) return;
    busy = true;
    failure = await stage(
      leaseOps(cfg, { ...v, section: lease?.section }),
      t('lan.label.lease', { name: v.name || v.mac }),
    );
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={lease ? t('lan.lease.editTitle', { name: lease.name || lease.mac }) : t('lan.lease.addTitle')}
  description={t('lan.lease.lead')}
  onClose={onclose}
  {busy}
  width={480}
>
  <form id="lease-form" class="form" onsubmit={save} novalidate>
    {#if !lease && devices.length > 1}
      <Select label={t('lan.lease.pick')} options={devices} bind:value={pick} onchange={fill} />
    {/if}
    <TextField
      label={t('lan.lease.name')}
      bind:value={name}
      hint={t('lan.lease.nameHint')}
      error={err('name')}
      autocomplete="off"
      spellcheck="false"
    />
    <TextField
      label={t('lan.lease.mac')}
      bind:value={mac}
      error={err('mac')}
      mono
      placeholder="00:11:22:33:44:55"
      autocomplete="off"
      spellcheck="false"
    />
    <TextField
      label={t('lan.lease.ip')}
      bind:value={ip}
      hint={t('lan.lease.ipHint')}
      error={err('ip')}
      inputmode="decimal"
      autocomplete="off"
    />
    {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button type="submit" form="lease-form" variant="primary" disabled={busy}>
      {t(lease ? 'lan.lease.save' : 'lan.lease.add')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
</style>
