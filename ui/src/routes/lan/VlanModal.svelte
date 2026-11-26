<!--
  @component
  Add a network on its own VLAN (name, VLAN id, router address, DHCP, kept apart from Home, tagged ports),
  or change which ports carry an existing VLAN tagged (and remove a VLAN added here). Untagged ports come
  from the port roles, so they are not edited here.
-->
<script lang="ts">
  import type { PortInfo } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { blockSize, intToIp } from '../setup/lan/ip';
  import { stage } from '../internet/stage';
  import { netTitle } from './format';
  import {
    addVlanOps,
    bridgePorts,
    MASKS,
    removeVlanOps,
    taggedOps,
    vlanDefaults,
    vlanErrors,
    type Configs,
    type Errors,
    type Network,
    type Vlan,
  } from './model';

  interface Props {
    cfg: Configs;
    networks: Network[];
    ports: PortInfo[];
    /** The VLAN to change; absent to add one. */
    vlan?: Vlan;
    onclose: () => void;
  }

  let { cfg, networks, ports, vlan, onclose }: Props = $props();

  // svelte-ignore state_referenced_locally
  const d = vlanDefaults(cfg, networks);
  let vid = $state(String(d.vid));
  let name = $state('');
  let address = $state(d.address);
  let mask = $state('24');
  let dhcp = $state(true);
  let isolated = $state(true);
  // svelte-ignore state_referenced_locally
  let tagged = $state<string[]>(vlan ? [...vlan.tagged] : []);
  let errors = $state<Errors>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const uid = $props.id();
  const custom = $derived(!!vlan?.network?.custom);
  const choices = $derived(bridgePorts(ports).filter((p) => !vlan?.untagged.includes(p.device)));
  const masks = MASKS.map((m) => ({ value: String(m), label: `${intToIp(2 ** 32 - blockSize(m))} (/${m})` }));
  const err = (f: string) => {
    const e = errors[f];
    return e ? t(`lan.error.${e.code}`, e.params) : undefined;
  };
  const title = $derived(
    vlan
      ? t('lan.vlan.editTitle', { vlan: vlan.vid, name: vlan.network ? netTitle(vlan.network) : '' })
      : t('lan.vlan.addTitle'),
  );

  function toggle(dev: string, on: boolean) {
    tagged = on ? [...tagged, dev] : tagged.filter((x) => x !== dev);
  }

  async function save(e: SubmitEvent) {
    e.preventDefault();
    if (vlan) {
      busy = true;
      failure = await stage(taggedOps(cfg, vlan, tagged), t('lan.label.tagged', { vlan: vlan.vid }));
      busy = false;
      if (!failure) onclose();
      return;
    }
    const v = {
      vid: Number(vid),
      name: name.trim(),
      address: address.trim(),
      mask: +mask,
      dhcp,
      isolated,
      tagged,
    };
    errors = vlanErrors(v, cfg, networks);
    if (Object.keys(errors).length) return;
    busy = true;
    failure = await stage(addVlanOps(cfg, v), t('lan.label.addVlan', { name: v.name, vlan: v.vid }));
    busy = false;
    if (!failure) onclose();
  }

  async function remove() {
    if (!vlan) return;
    busy = true;
    failure = await stage(removeVlanOps(cfg, vlan.vid), t('lan.label.removeVlan', { vlan: vlan.vid }));
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  {title}
  description={t(vlan ? 'lan.vlan.editLead' : 'lan.vlan.addLead')}
  onClose={onclose}
  {busy}
  width={520}
>
  <form id="vlan-form" class="form" onsubmit={save} novalidate>
    {#if !vlan}
      <TextField
        label={t('lan.vlan.name')}
        bind:value={name}
        hint={t('lan.vlan.nameHint')}
        error={err('name')}
        autocomplete="off"
        maxlength={32}
      />
      <div class="two">
        <TextField
          label={t('lan.vlan.id')}
          bind:value={vid}
          hint={t('lan.vlan.idHint')}
          error={err('vid')}
          inputmode="numeric"
          autocomplete="off"
        />
        <TextField
          label={t('lan.net.address')}
          bind:value={address}
          error={err('address')}
          inputmode="decimal"
          autocomplete="off"
        />
      </div>
      <Select label={t('lan.net.mask')} options={masks} bind:value={mask} error={err('mask')} />
      <Toggle label={t('lan.net.dhcp')} description={t('lan.net.dhcpText')} bind:checked={dhcp} />
      <Toggle
        label={t('lan.vlan.isolated')}
        description={t('lan.vlan.isolatedText')}
        bind:checked={isolated}
      />
    {:else if vlan.untagged.length}
      <p class="muted">
        {t('lan.vlan.untaggedNote', {
          ports: vlan.untagged.map((dv) => ports.find((p) => p.device === dv)?.label ?? dv).join(', '),
        })}
      </p>
    {/if}
    <fieldset>
      <legend id="{uid}-tagged">{t('lan.vlan.taggedOn')}</legend>
      <p class="muted small">{t('lan.vlan.taggedText')}</p>
      {#if choices.length}
        <div class="ports">
          {#each choices as p (p.device)}
            <label class="check">
              <input
                type="checkbox"
                checked={tagged.includes(p.device)}
                onchange={(e) => toggle(p.device, e.currentTarget.checked)}
              />
              <span>{t('ports.port', { label: p.label })}</span>
            </label>
          {/each}
        </div>
      {:else}
        <p class="muted small">{t('lan.vlan.noPorts')}</p>
      {/if}
    </fieldset>
    {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    {#if vlan && custom}
      <Button variant="danger-quiet" onclick={remove} disabled={busy} class="left">
        {t('lan.vlan.remove')}
      </Button>
    {/if}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button type="submit" form="vlan-form" variant="primary" disabled={busy}>
      {t(vlan ? 'lan.vlan.save' : 'lan.vlan.add')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .two {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(160px, 1fr));
    gap: 12px;
  }
  fieldset {
    border: 0;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  legend {
    font-weight: 600;
    font-size: 14px;
    padding: 0;
  }
  .ports {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .check {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    min-height: 36px;
    padding: 0 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    cursor: pointer;
    font-size: 13px;
  }
  .check:has(input:checked) {
    border-color: var(--accent);
    background: var(--accent-tint);
  }
  .check input {
    width: 16px;
    height: 16px;
    margin: 0;
    accent-color: var(--accent);
  }
  .check:has(input:focus-visible) {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .muted {
    margin: 0;
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  :global(.left) {
    margin-right: auto;
  }
  @media (pointer: coarse) {
    .check {
      min-height: var(--touch-target);
    }
  }
</style>
