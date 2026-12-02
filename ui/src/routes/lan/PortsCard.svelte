<!--
  @component
  The rear panel with each port's role and what is plugged in. "Edit port roles" opens the same editor as the
  setup wizard's Port roles step in place; Save stages the roles with `ports.setRoles` (safe apply).
-->
<script lang="ts">
  import { tick } from 'svelte';
  import { backend, type PortInfo, type PortRoles, type WizardIssue } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import PortPanel, { type Port } from '$lib/components/PortPanel.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import { describeError } from '$lib/states/describe';
  import RolesEditor from '../setup/ports/RolesEditor.svelte';
  import { portName, speedLabel } from '../setup/ports/roles';

  interface Props {
    ports: PortInfo[];
    suggested: PortRoles;
    model: string;
    /** Network name per role, for the line under each port. */
    netName: (p: PortInfo) => string;
    /**
     * Name of the Wi-Fi uplink when the router has one (repeater mode, #182): no port needs to be
     * Internet then, `ports.setRoles` accepts it.
     */
    wwan?: string;
  }

  let { ports, suggested, model, netName, wwan }: Props = $props();

  const uid = $props.id();
  let editing = $state(false);
  let roles: PortRoles = $state({});
  let issues: WizardIssue[] = $state([]);
  let failure = $state('');
  let busy = $state(false);

  const here = $derived(ports.find((p) => p.is_request_port));
  const changed = $derived(ports.some((p) => (roles[p.device] ?? p.role) !== p.role));
  const noWan = $derived(!ports.some((p) => (roles[p.device] ?? p.role) === 'wan') && wwan === undefined);
  const panel = $derived<Port[]>(
    ports.map((p) => ({
      label: p.label,
      role: p.role,
      link: p.carrier ? 'up' : 'down',
      speed: speedLabel(p.speed),
      here: p.is_request_port,
    })),
  );

  async function edit() {
    roles = Object.fromEntries(ports.map((p) => [p.device, p.role]));
    issues = [];
    failure = '';
    editing = true;
    await tick();
    document.getElementById(`${uid}-editor`)?.focus();
  }

  async function cancel() {
    editing = false;
    await tick();
    document.getElementById(`${uid}-edit`)?.focus();
  }

  async function save() {
    busy = true;
    failure = '';
    const r = await backend.ports.setRoles($state.snapshot(roles));
    busy = false;
    if (r.ok) {
      await apply.refresh();
      return cancel();
    }
    const fields = r.error.kind === 'invalid' ? (r.error.fields ?? {}) : {};
    issues = Object.entries(fields).map(([field, code]) => ({
      step: 'ports',
      field: `ports.${field}`,
      code,
    })) as WizardIssue[];
    if (!issues.length)
      failure =
        r.error.kind === 'conflict'
          ? t('apply.conflict.stage')
          : `${describeError(r.error).reason} ${describeError(r.error).fix}`;
    await tick();
    document.getElementById(`${uid}-issues`)?.focus();
  }
</script>

<Card title={t('lan.ports.title')} meta={here ? t('lan.ports.here', { label: here.label }) : undefined}>
  {#snippet action()}
    {#if !editing}
      <Button id="{uid}-edit" variant="ghost" size="sm" icon="settings" onclick={edit}>
        {t('lan.ports.edit')}
      </Button>
    {/if}
  {/snippet}
  {#if editing}
    <div class="editor" id="{uid}-editor" tabindex="-1" aria-label={t('lan.ports.editing')}>
      <RolesEditor
        {ports}
        bind:roles
        {suggested}
        {model}
        bind:issues
        issuesId="{uid}-issues"
        noWanText={wwan === undefined ? t('lan.ports.noWan') : t('lan.ports.noWanRepeater', { ssid: wwan })}
      />
      {#if failure}
        <div id="{uid}-issues" tabindex="-1">
          <Banner tone="danger" title={t('lan.ports.failed')}>{failure}</Banner>
        </div>
      {/if}
      <div class="foot">
        <span class="hint">{t('lan.ports.hint')}</span>
        <Button onclick={cancel} disabled={busy}>{t('common.cancel')}</Button>
        <Button variant="primary" onclick={save} disabled={busy || !changed || noWan}>
          {t('lan.ports.save')}
        </Button>
      </div>
    </div>
  {:else}
    <div class="panel-wrap">
      <PortPanel
        ports={panel}
        caption={model ? t('setup.ports.caption', { model }) : t('setup.ports.captionPlain')}
        label={t('lan.ports.panel')}
      />
    </div>
    <ul class="devs" aria-label={t('lan.ports.plugged')}>
      {#each ports as p (p.device)}
        <li>
          <span class="tag"><RoleTag role={p.role}>{t(`setup.ports.tag.${p.role}`)}</RoleTag></span>
          <strong>{t('ports.port', { label: p.label })}: {portName(p)}</strong>
          <span class="muted">
            {netName(p)}{#if p.is_request_port}<span class="m-only">
                · {t('setup.ports.here.short')}
              </span>{/if}
          </span>
        </li>
      {/each}
    </ul>
  {/if}
</Card>

<style>
  .editor {
    display: flex;
    flex-direction: column;
    gap: 16px;
    outline: none;
  }
  .foot {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
    justify-content: flex-end;
    padding-top: 12px;
    border-top: 1px solid var(--border);
  }
  .hint {
    flex: 1 1 240px;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .devs {
    margin: 0;
    padding: 0 16px;
    list-style: none;
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(110px, 1fr));
    gap: 10px;
    font-size: 12px;
    line-height: 16px;
    text-align: center;
  }
  .devs li {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .devs strong {
    font-size: 13px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .tag,
  .m-only {
    display: none;
  }
  @media (max-width: 639.98px) {
    .panel-wrap {
      display: none;
    }
    .m-only {
      display: inline;
    }
    .devs {
      grid-template-columns: minmax(0, 1fr);
      text-align: left;
      padding: 0;
      gap: 0;
    }
    .devs li {
      display: grid;
      grid-template-columns: 64px minmax(0, 1fr);
      column-gap: 10px;
      align-items: center;
      padding: 8px 0;
      border-top: 1px solid var(--border);
    }
    .devs li:first-child {
      border-top: 0;
    }
    .tag {
      display: block;
      grid-row: span 2;
    }
    .foot :global(.btn) {
      min-height: var(--touch-target);
    }
  }
</style>
