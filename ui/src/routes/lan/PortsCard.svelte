<!--
  @component
  The rear panel with each port's role and what is plugged in. "Edit port roles" opens the same editor as the
  setup wizard's Port roles step in place; Save stages the roles with `ports.setRoles` (safe apply).
  "Reorder" (#212) puts the ports in the order printed on the case: drag a port, or use its move left/right
  buttons; Save stages `orbo.main.port_order` (safe apply, like the other `orbo.main` preferences) and every
  screen then lists the ports in that order.
  A switch (#401), or any device with many ports or with PoE (#402): pick a port on the panel to see what it does (PortDetails).
-->
<script lang="ts">
  import { tick, untrack } from 'svelte';
  import {
    backend,
    type Client,
    type PortInfo,
    type PortRoles,
    type TvService,
    type WizardIssue,
  } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import PortPanel, { DENSE, type Port } from '$lib/components/PortPanel.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import RolesEditor from '../setup/ports/RolesEditor.svelte';
  import { panelPort, portName } from '../setup/ports/roles';
  import { poeText, watts } from './poe';
  import PoeActions from './PoeActions.svelte';
  import PoeTotal from './PoeTotal.svelte';
  import PortDetails from './PortDetails.svelte';
  import { portRates, reading, type PortRate, type PortReading } from './rates';
  import { moveTo, portOrderOps } from './order';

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
    /** Switch mode (#401). */
    isSwitch?: boolean;
    /** A port can be the TV box's (#425). */
    tv?: TvService;
    /** The known devices, for the picked port. */
    clients?: Client[];
  }

  let { ports, suggested, model, netName, wwan, isSwitch = false, tv, clients = [] }: Props = $props();

  // ── PoE (#402): asked once, then only on a device that has it ──
  const power = resource(() => backend.poe.status(), { poll: 5_000, connection: null });
  const poe = $derived(power.data?.available ? power.data : undefined);
  $effect(() => {
    if (power.status === 'loading') return;
    const cut = Object.values(poe?.ports ?? {}).some((p) => p.restarting);
    power.setPoll(poe ? (cut ? 2_000 : 5_000) : 0);
  });
  let step = apply.step;
  $effect(() => {
    if (step === apply.step) return;
    step = apply.step;
    if (untrack(() => poe)) void power.reload();
  });

  // ── one port at a time (#401) ──
  const byPort = $derived(isSwitch || ports.length > DENSE || !!poe);
  let picked = $state<string>();
  const current = $derived(
    ports.find((p) => p.device === picked) ??
      ports.find((p) => p.is_request_port) ??
      ports.find((p) => p.carrier) ??
      ports[0],
  );
  let last: PortReading | undefined;
  let rates = $state.raw<Record<string, PortRate>>({});
  $effect(() => {
    const now = reading(ports, Date.now());
    // Under a second apart is the same poll read again (an edit was staged).
    if (last && now.at - last.at < 1000) return;
    if (last) rates = portRates(last, now);
    last = now;
  });

  const uid = $props.id();
  let editing = $state(false);
  let roles: PortRoles = $state({});
  let serial = $state(''); // TV box port (#425)
  let issues: WizardIssue[] = $state([]);
  let failure = $state('');
  let busy = $state(false);

  // ── reorder (#212) ──
  let ordering = $state(false);
  let order: string[] = $state([]);
  let dragging: string | null = $state(null);
  let announce = $state('');
  const byDevice = $derived(new Map(ports.map((p) => [p.device, p])));
  const ordered = $derived(order.map((d) => byDevice.get(d)).filter((p): p is PortInfo => !!p));
  const orderOps = $derived(
    portOrderOps(
      ports.map((p) => p.device),
      ordered.map((p) => p.device),
    ),
  );

  async function reorder() {
    order = ports.map((p) => p.device);
    failure = '';
    announce = '';
    ordering = true;
    await tick();
    document.getElementById(`${uid}-order`)?.focus();
  }

  async function stopReorder() {
    ordering = false;
    dragging = null;
    await tick();
    document.getElementById(`${uid}-reorder`)?.focus();
  }

  async function move(device: string, delta: -1 | 1) {
    const from = order.indexOf(device);
    const to = from + delta;
    if (from < 0 || to < 0 || to >= order.length) return;
    order = moveTo(order, from, to);
    const p = byDevice.get(device);
    announce = t('lan.ports.order.moved', { label: p?.label ?? device, n: to + 1, total: order.length });
    await tick();
    // Keep focus on the moved port; at an edge its button in that direction is gone, use the other one.
    const dir = delta < 0 ? 'left' : 'right';
    const other = delta < 0 ? 'right' : 'left';
    (
      document.getElementById(`${uid}-mv-${device}-${dir}`) ??
      document.getElementById(`${uid}-mv-${device}-${other}`)
    )?.focus();
  }

  function dragStart(e: DragEvent, device: string) {
    dragging = device;
    e.dataTransfer?.setData('text/plain', device);
    if (e.dataTransfer) e.dataTransfer.effectAllowed = 'move';
  }

  function dragOver(e: DragEvent, device: string) {
    if (!dragging) return;
    e.preventDefault();
    if (e.dataTransfer) e.dataTransfer.dropEffect = 'move';
    if (dragging === device) return;
    order = moveTo(order, order.indexOf(dragging), order.indexOf(device));
  }

  function dragEnd() {
    if (dragging) {
      const p = byDevice.get(dragging);
      announce = t('lan.ports.order.moved', {
        label: p?.label ?? dragging,
        n: order.indexOf(dragging) + 1,
        total: order.length,
      });
    }
    dragging = null;
  }

  async function saveOrder() {
    busy = true;
    failure = '';
    const r = await apply.stage(orderOps, t('lan.ports.order.change'));
    busy = false;
    if (r.ok) return stopReorder();
    failure =
      r.error.kind === 'conflict'
        ? t('apply.conflict.stage')
        : `${describeError(r.error).reason} ${describeError(r.error).fix}`;
    await tick();
    document.getElementById(`${uid}-order-failed`)?.focus();
  }

  const here = $derived(ports.find((p) => p.is_request_port));
  const newSerial = $derived(Object.values(roles).includes('tv') && serial.trim() !== (tv?.serial ?? ''));
  const changed = $derived(newSerial || ports.some((p) => (roles[p.device] ?? p.role) !== p.role));
  const noWan = $derived(
    !isSwitch && !ports.some((p) => (roles[p.device] ?? p.role) === 'wan') && wwan === undefined,
  );
  const panel = $derived<Port[]>(
    ports.map((p) => {
      const base = panelPort(p);
      if (!byPort) return base;
      const w = poe?.ports?.[p.device];
      if (w?.state !== 'on') return { ...base, selected: p === current, note: portName(p) };
      return {
        ...base,
        selected: p === current,
        note: `${portName(p)}, ${watts(w.watts ?? 0)} W`,
        marks: [...(base.marks ?? []), { icon: 'bolt', label: t('lan.poe.gives') }],
      };
    }),
  );

  async function edit() {
    roles = Object.fromEntries(ports.map((p) => [p.device, p.role]));
    serial = tv?.serial ?? '';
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
    const r = await backend.ports.setRoles(
      $state.snapshot(roles),
      newSerial ? { serial: serial.trim() } : undefined,
    );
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
    {#if !editing && !ordering}
      <span class="actions">
        {#if ports.length > 1}
          <Button id="{uid}-reorder" variant="ghost" size="sm" onclick={reorder}>
            {t('lan.ports.order.edit')}
          </Button>
        {/if}
        <Button id="{uid}-edit" variant="ghost" size="sm" icon="settings" onclick={edit}>
          {t('lan.ports.edit')}
        </Button>
      </span>
    {/if}
  {/snippet}
  {#if editing}
    <div class="editor" id="{uid}-editor" tabindex="-1" aria-label={t('lan.ports.editing')}>
      <RolesEditor
        {ports}
        bind:roles
        {suggested}
        {isSwitch}
        tv={tv?.provider}
        bind:serial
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
  {:else if ordering}
    <div class="editor" id="{uid}-order" tabindex="-1" aria-label={t('lan.ports.order.editing')}>
      <p class="intro">{t('lan.ports.order.intro')}</p>
      <div class="panel-wrap">
        <PortPanel
          ports={ordered.map((p) => panelPort(p))}
          caption={model ? t('setup.ports.caption', { model }) : t('setup.ports.captionPlain')}
          label={t('lan.ports.order.preview')}
        />
      </div>
      <ol class="order" aria-label={t('lan.ports.order.list')}>
        {#each ordered as p, i (p.device)}
          <li
            class={['item', dragging === p.device && 'dragging']}
            draggable="true"
            ondragstart={(e) => dragStart(e, p.device)}
            ondragover={(e) => dragOver(e, p.device)}
            ondrop={(e) => e.preventDefault()}
            ondragend={dragEnd}
            data-device={p.device}
          >
            <span class="grip" aria-hidden="true">⋮⋮</span>
            <span class="what">
              <strong>{t('ports.port', { label: p.label })}</strong>
              <span class="muted">{portName(p)}</span>
            </span>
            <span class="moves">
              {#if i > 0}
                <Button
                  id="{uid}-mv-{p.device}-left"
                  size="sm"
                  icon="chevron-left"
                  iconOnly
                  aria-label={t('lan.ports.order.left', { label: p.label })}
                  onclick={() => move(p.device, -1)}
                />
              {/if}
              {#if i < ordered.length - 1}
                <Button
                  id="{uid}-mv-{p.device}-right"
                  size="sm"
                  icon="chevron-right"
                  iconOnly
                  aria-label={t('lan.ports.order.right', { label: p.label })}
                  onclick={() => move(p.device, 1)}
                />
              {/if}
            </span>
          </li>
        {/each}
      </ol>
      <p class="sr-only" aria-live="polite">{announce}</p>
      {#if failure}
        <div id="{uid}-order-failed" tabindex="-1">
          <Banner tone="danger" title={t('lan.ports.order.failed')}>{failure}</Banner>
        </div>
      {/if}
      <div class="foot">
        <span class="hint">{t('lan.ports.hint')}</span>
        <Button onclick={stopReorder} disabled={busy}>{t('common.cancel')}</Button>
        <Button variant="primary" onclick={saveOrder} disabled={busy || !orderOps.length}>
          {t('lan.ports.order.save')}
        </Button>
      </div>
    </div>
  {:else}
    <div class={['panel-wrap', byPort && 'always']}>
      <PortPanel
        ports={panel}
        onSelect={byPort ? (x) => (picked = ports.find((p) => p.label === x.label)?.device) : undefined}
        caption={model ? t('setup.ports.caption', { model }) : t('setup.ports.captionPlain')}
        label={t('lan.ports.panel')}
      />
    </div>
    {#if byPort}
      {#if poe}<PoeTotal {poe} />{/if}
      {#if current}
        {const w = $derived(poe?.ports?.[current.device])}
        {#snippet powerActions()}
          {#if w}
            <PoeActions
              port={current}
              poe={w}
              onChange={(s) => {
                if (s) power.data = s;
                void power.reload();
              }}
            />
          {/if}
        {/snippet}
        <PortDetails
          facts={w ? [{ label: t('lan.poe.fact'), value: poeText(w) }] : []}
          actions={w ? powerActions : undefined}
          port={current}
          net={netName(current)}
          rate={rates[current.device]}
          devices={clients.filter(
            (c) => c.online && c.connection.type === 'wired' && c.connection.device === current.device,
          )}
        />
      {/if}
    {:else}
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
  {/if}
</Card>

<style>
  .editor {
    display: flex;
    flex-direction: column;
    gap: 16px;
    outline: none;
  }
  .actions {
    display: inline-flex;
    flex-wrap: wrap;
    gap: 4px;
  }
  .intro {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .order {
    margin: 0;
    padding: 0;
    list-style: none;
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(150px, 1fr));
    gap: 8px;
  }
  .item {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 8px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    cursor: grab;
    min-width: 0;
  }
  .item.dragging {
    opacity: 0.5;
    border-style: dashed;
  }
  .grip {
    color: var(--ink-muted);
    letter-spacing: -3px;
    user-select: none;
  }
  .what {
    display: flex;
    flex-direction: column;
    flex: 1 1 auto;
    min-width: 0;
    font-size: 12px;
    line-height: 16px;
  }
  .what strong {
    font-size: 13px;
  }
  .what span {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .moves {
    display: inline-flex;
    gap: 4px;
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip: rect(0 0 0 0);
    white-space: nowrap;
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
    .panel-wrap:not(.always) {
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
    .foot :global(.btn),
    .moves :global(.btn) {
      min-height: var(--touch-target);
      min-width: var(--touch-target);
    }
    .order {
      grid-template-columns: minmax(0, 1fr);
    }
    /* The list runs top to bottom here: left/right (earlier/later on the case) point up/down. */
    .moves :global(svg) {
      transform: rotate(90deg);
    }
  }
</style>
