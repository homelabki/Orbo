<!--
  @component
  Create a group or edit one (#57): name, devices, rules on or off, delete. Stages `orbo.parental setGroup`
  (or `deleteGroup`) into safe apply.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { groupInput, type Group, type Known } from './model';
  import { stage, type Failure } from './stage';

  interface Props {
    /** Absent: a new group. */
    group?: Group;
    devices: Known[];
    onclose: () => void;
  }

  let { group, devices, onclose }: Props = $props();

  let name = $state(untrack(() => group?.name ?? ''));
  let macs = $state<string[]>(untrack(() => [...(group?.macs ?? [])]));
  let enabled = $state(untrack(() => group?.enabled ?? true));
  let busy = $state(false);
  let failure = $state<Failure | null>(null);
  let confirmDelete = $state(false);

  // Members first, then the rest in the order the router lists them.
  const choices = $derived.by(() => {
    const first = untrack(() => group?.macs ?? []);
    return [...devices].sort((a, b) => Number(first.includes(b.mac)) - Number(first.includes(a.mac)));
  });

  function toggle(mac: string, on: boolean) {
    macs = on ? [...macs, mac] : macs.filter((m) => m !== mac);
  }

  async function save() {
    busy = true;
    const input = group
      ? groupInput(group, { name: name.trim(), macs, enabled })
      : { name: name.trim(), macs, enabled, filter: 'off' as const };
    failure = await stage(() => backend.parental.setGroup(input));
    busy = false;
    if (!failure) onclose();
  }

  async function remove() {
    if (!group) return;
    if (!confirmDelete) {
      confirmDelete = true;
      return;
    }
    busy = true;
    failure = await stage(() => backend.parental.deleteGroup(group.id));
    busy = false;
    if (!failure) onclose();
  }

  const nameError = $derived(failure?.fields['group.name']);
  const macError = $derived(
    failure?.fields['group.macs'] ??
      Object.entries(failure?.fields ?? {}).find(([k]) => k.startsWith('group.macs.'))?.[1],
  );
</script>

<Modal
  open
  title={group ? t('parental.group.editTitle', { name: group.name }) : t('parental.group.createTitle')}
  description={t('parental.group.dialogText')}
  onClose={onclose}
  {busy}
  width={560}
>
  <div class="fields">
    <TextField
      label={t('parental.group.name')}
      bind:value={name}
      maxlength={64}
      error={nameError}
      disabled={busy}
      autocomplete="off"
    />
    <fieldset class="devices">
      <legend>{t('parental.group.pick')}</legend>
      {#if macError}<p class="error" role="alert">{macError}</p>{/if}
      {#if choices.length}
        <ul>
          {#each choices as d (d.mac)}
            <li>
              <label class="pick">
                <input
                  type="checkbox"
                  checked={macs.includes(d.mac)}
                  disabled={busy}
                  onchange={(e) => toggle(d.mac, (e.currentTarget as HTMLInputElement).checked)}
                />
                <span class="who">
                  <strong>{d.name}</strong>
                  <span class="muted mono">{[d.ip, d.mac].filter(Boolean).join(' · ')}</span>
                </span>
              </label>
            </li>
          {/each}
        </ul>
      {:else}
        <p class="muted small">{t('parental.group.noKnown')}</p>
      {/if}
    </fieldset>
    <Toggle
      label={t('parental.group.enabled')}
      description={t('parental.group.enabledText')}
      bind:checked={enabled}
      disabled={busy}
    />
  </div>

  {#if confirmDelete && group}
    <Banner tone="danger" flat>{t('parental.group.deleteConfirm', { name: group.name })}</Banner>
  {/if}
  {#if failure}
    <Banner tone="danger" title={t('parental.saveFailed')} flat>{failure.message}</Banner>
  {/if}

  {#snippet footer()}
    {#if group}
      <Button variant="danger-quiet" onclick={remove} disabled={busy} class="parental-delete">
        {confirmDelete ? t('parental.group.deleteYes') : t('parental.group.delete')}
      </Button>
    {/if}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" onclick={save} disabled={busy || !name.trim()}>
      {group ? t('parental.save') : t('parental.group.create')}
    </Button>
  {/snippet}
</Modal>

<style>
  .fields {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .devices {
    border: 0;
    margin: 0;
    padding: 0;
    min-width: 0;
  }
  legend {
    font-size: 13px;
    font-weight: 600;
    margin-bottom: 8px;
    padding: 0;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    max-height: 280px;
    overflow-y: auto;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  li + li {
    border-top: 1px solid var(--border);
  }
  .pick {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: var(--touch-target);
    padding: 6px 12px;
    cursor: pointer;
  }
  .pick input {
    width: 18px;
    height: 18px;
    flex-shrink: 0;
    accent-color: var(--accent);
  }
  .who {
    display: flex;
    flex-direction: column;
    min-width: 0;
    overflow-wrap: anywhere;
    font-size: 14px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .error {
    color: var(--danger);
    font-size: 13px;
    margin: 0 0 8px;
  }
  :global(.parental-delete) {
    margin-right: auto;
  }
</style>
