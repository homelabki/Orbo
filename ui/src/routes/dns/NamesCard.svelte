<!--
  @component
  Local names (#361): names given to addresses (`domain`) and other names for them (`cname`), suggestions
  from devices with a fixed address, and, read-only, the names DHCP and the router already give. Plain UCI
  ops on `dhcp`, staged into safe apply.
-->
<script lang="ts">
  import { tick } from 'svelte';
  import type { Client, DhcpLease } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import Table, { type Column } from '$lib/components/Table.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { luciUrl } from '$lib/luci';
  import { localDomain, type Configs } from './model';
  import {
    fixedDevices,
    givenNames,
    isBroken,
    localNames,
    preview,
    removeName,
    saveName,
    shortName,
    targets,
    type FixedDevice,
    type GivenName,
    type LocalName,
    type NameCheck,
    type NameError,
  } from './names';
  import { stageOps, type Failure } from './stage';

  interface Props {
    cfg: Configs;
    leases?: { dhcp_leases: DhcpLease[]; dhcp6_leases: DhcpLease[] } | null;
    clients: Client[];
  }

  let { cfg, leases, clients }: Props = $props();

  const domain = $derived(localDomain(cfg).toLowerCase());
  const own = $derived(localNames(cfg));
  const given = $derived(givenNames(cfg, [...(leases?.dhcp_leases ?? []), ...(leases?.dhcp6_leases ?? [])]));
  const devices = $derived(fixedDevices(cfg, given, clients));
  const deviceAt = (ip: string) =>
    devices.find((d) => d.ip === ip)?.label ??
    clients.find((c) => c.ipv4 === ip || c.ipv6.includes(ip))?.name;

  /* the form: `to` is a fixed address, "other" (typed address) or "alias" */
  let editing = $state<LocalName | null>(null);
  let name = $state('');
  let to = $state('other');
  let address = $state('');
  let target = $state('');
  let error = $state<NameError | null>(null);
  let failure = $state<Failure | null>(null);
  let removeError = $state<string | null>(null);
  let busy = $state(false);
  let form = $state<HTMLFormElement>();

  const alias = $derived(to === 'alias');
  const toOptions = $derived([
    ...(editing?.kind === 'alias'
      ? []
      : devices.map((d) => ({ value: d.ip, label: `${d.label} (${d.ip})` }))),
    ...(editing?.kind === 'alias' ? [] : [{ value: 'other', label: t('dns.names.toOther') }]),
    // A `domain` section cannot become a `cname` one, so the choice is only there for a new name.
    ...(editing?.kind === 'address' ? [] : [{ value: 'alias', label: t('dns.names.toAlias') }]),
  ]);
  const targetOptions = $derived([
    { value: '', label: t('dns.names.targetPick'), disabled: true },
    ...targets(
      own.filter((o) => o.section !== editing?.section),
      given,
    ),
  ]);
  const answers = $derived(preview(name, cfg));

  const errorText = (e: NameError) =>
    e.ip
      ? t('dns.names.err.takenBy', { name: e.name, ip: e.ip })
      : t(`dns.names.err.${e.code}`, { name: e.name });
  const errorOn = (field: NameError['field']) => (error?.field === field ? errorText(error) : undefined);

  function reset() {
    editing = null;
    name = address = target = '';
    to = 'other';
    error = null;
    failure = null;
  }

  async function focusName() {
    await tick();
    form?.querySelector('input')?.focus();
  }

  function edit(e: LocalName) {
    reset();
    removeError = null;
    editing = e;
    name = shortName(e.names[0]!, domain);
    if (e.kind === 'alias') {
      to = 'alias';
      target = isBroken(e, own, given) ? '' : e.value;
    } else if (devices.some((d) => d.ip === e.value)) to = e.value;
    else address = e.value;
    void focusName();
  }

  function use(d: FixedDevice) {
    reset();
    name = d.suggest ?? '';
    to = d.ip;
    void focusName();
  }

  /** A device picked before a name is typed brings its suggested name. */
  function picked(value: string) {
    const d = devices.find((x) => x.ip === value);
    if (!editing && !name.trim() && d?.suggest) name = d.suggest;
  }

  async function stage(check: NameCheck & { ok: true }, label: string) {
    busy = true;
    const f = await stageOps(check.ops, label);
    busy = false;
    return f;
  }

  async function save(e: SubmitEvent) {
    e.preventDefault();
    error = null;
    failure = null;
    const check = saveName(
      cfg,
      given,
      { name, kind: alias ? 'alias' : 'address', value: alias ? target : to === 'other' ? address : to },
      editing,
    );
    if (!check.ok) return (error = check.error);
    failure = await stage(check, t('dns.names.label.save', { name: answers ?? name }));
    if (!failure) reset();
  }

  async function remove(e: LocalName) {
    removeError = null;
    const check = removeName(cfg, given, e);
    if (!check.ok) return (removeError = errorText(check.error));
    const f = await stage(check, t('dns.names.label.remove', { name: e.names[0] ?? '' }));
    if (f) removeError = f.message;
    else if (editing?.section === e.section) reset();
  }

  type GivenRow = GivenName & { key: string };
  const givenRows = $derived<GivenRow[]>(given.map((g) => ({ ...g, key: `${g.name} ${g.ip ?? ''}` })));
  const givenCols: Column<GivenRow>[] = [
    { key: 'name', label: t('dns.names.col.name'), mono: true },
    { key: 'ip', label: t('dns.names.col.address'), mono: true },
    { key: 'source', label: t('dns.names.col.source'), muted: true },
  ];
  const suggestions = $derived(devices.filter((d) => d.suggest));
</script>

<Card title={t('dns.names.title')} meta={domain ? t('dns.names.meta', { domain }) : undefined}>
  <p class="muted">{t('dns.names.intro')}</p>

  {#if own.length}
    <ul class="rows" aria-label={t('dns.names.list')}>
      {#each own as e (e.section)}
        {const label = $derived(e.names.join(', '))}
        <li class="row">
          <span class="row-text">
            <strong class="mono">{label}</strong>
            {#if e.kind === 'alias'}
              <span class="tiny muted">{t('dns.names.aliasOf', { name: e.value })}</span>
              {#if isBroken(e, own, given)}
                <span class="tiny bad">{t('dns.names.broken', { name: e.value })}</span>
              {/if}
            {:else}
              {const device = $derived(deviceAt(e.value))}
              <span class="tiny muted">
                <span class="mono">{e.value}</span>{device ? ` · ${device}` : ''}
              </span>
            {/if}
          </span>
          {#if e.editable}
            <Button
              size="sm"
              variant="ghost"
              disabled={busy}
              aria-label={t('dns.names.edit', { name: label })}
              onclick={() => edit(e)}
            >
              {t('dns.names.editShort')}
            </Button>
            <Button
              size="sm"
              variant="ghost"
              icon="close"
              iconOnly
              disabled={busy}
              aria-label={t('dns.names.remove', { name: label })}
              title={t('dns.names.remove', { name: label })}
              onclick={() => remove(e)}
            />
          {:else}
            <Badge tone="neutral">{t('dns.names.luci')}</Badge>
            <Button size="sm" variant="ghost" iconEnd="external" href={luciUrl()} target="_blank">
              LuCI
            </Button>
          {/if}
        </li>
      {/each}
    </ul>
  {:else}
    <p class="muted">{t('dns.names.none')}</p>
  {/if}
  {#if removeError}
    <Banner tone="danger" flat>{removeError}</Banner>
  {/if}

  {#if suggestions.length && !editing}
    <div class="suggest" role="group" aria-label={t('dns.names.suggested')}>
      <span class="tiny muted">{t('dns.names.suggested')}</span>
      <div class="chips">
        {#each suggestions as d (d.ip)}
          <Button
            size="sm"
            icon="plus"
            aria-label={t('dns.names.use', { device: d.label, name: d.suggest! })}
            onclick={() => use(d)}
          >
            {d.suggest}
          </Button>
        {/each}
      </div>
    </div>
  {/if}

  <form
    class="form"
    bind:this={form}
    onsubmit={save}
    aria-label={editing ? t('dns.names.editTitle', { name: editing.names[0]! }) : t('dns.names.addTitle')}
  >
    <TextField
      class="field"
      label={t('dns.names.name')}
      placeholder="nas"
      mono
      autocomplete="off"
      autocapitalize="none"
      spellcheck={false}
      hint={answers ? t('dns.names.answers', { name: answers }) : t('dns.names.nameHint')}
      error={errorOn('name')}
      bind:value={name}
    />
    <Select
      class="field"
      label={t('dns.names.to')}
      options={toOptions}
      error={to === 'other' || alias ? undefined : errorOn('value')}
      bind:value={to}
      onchange={(e) => picked(e.currentTarget.value)}
    />
    {#if alias}
      <Select
        class="field"
        label={t('dns.names.target')}
        options={targetOptions}
        error={errorOn('value')}
        bind:value={target}
      />
    {:else if to === 'other'}
      <TextField
        class="field"
        label={t('dns.names.address')}
        placeholder="192.168.1.10"
        mono
        autocomplete="off"
        hint={t('dns.names.addressHint')}
        error={errorOn('value')}
        bind:value={address}
      />
    {/if}
    <div class="actions">
      <Button type="submit" icon={editing ? undefined : 'plus'} disabled={busy || !name.trim()}>
        {editing ? t('dns.names.save') : t('dns.names.add')}
      </Button>
      {#if editing}
        <Button variant="ghost" onclick={reset}>{t('dns.names.cancel')}</Button>
      {/if}
    </div>
  </form>
  {#if failure}
    <Banner tone="danger" flat>{failure.message}</Banner>
  {/if}

  {#if givenRows.length}
    <details>
      <summary>{t('dns.names.given', { count: givenRows.length })}</summary>
      <p class="muted">{t('dns.names.givenText')}</p>
      <Table dense caption={t('dns.names.givenText')} columns={givenCols} rows={givenRows} rowKey="key">
        {#snippet cell({ row, column })}
          {#if column.key === 'name'}
            <span class="wrap">{row.name}</span>
          {:else if column.key === 'ip'}
            <span class="wrap">{row.ip ?? '—'}</span>
          {:else}
            {t(`dns.names.src.${row.source}`)}{row.live ? '' : `, ${t('dns.names.waiting')}`}
          {/if}
        {/snippet}
      </Table>
    </details>
  {/if}
</Card>

<style>
  .rows {
    list-style: none;
    margin: 0;
    padding: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 8px 14px;
    border-bottom: 1px solid var(--border);
  }
  .row:last-child {
    border-bottom: 0;
  }
  .row-text {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .row-text strong {
    font-size: 13px;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .muted {
    margin: 0;
    color: var(--ink-muted);
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
  }
  .bad {
    color: var(--danger);
  }
  .wrap {
    overflow-wrap: anywhere;
  }
  .suggest {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .form {
    display: flex;
    flex-wrap: wrap;
    gap: 12px;
    align-items: flex-start;
  }
  .form :global(.field) {
    flex: 1 1 200px;
  }
  /* In line with the inputs, under their 18 px label and 6 px gap. */
  .actions {
    display: flex;
    gap: 8px;
    padding-top: 24px;
  }
  summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
  }
  details[open] > summary {
    margin-bottom: 8px;
  }
  details > p {
    margin-bottom: 8px;
  }
  @media (pointer: coarse) {
    summary {
      display: flex;
      align-items: center;
      min-height: var(--touch-target);
    }
  }
  @media (max-width: 520px) {
    .form {
      flex-direction: column;
      align-items: stretch;
    }
    .form :global(.field) {
      flex: none;
    }
    .actions {
      padding-top: 0;
    }
  }
</style>
