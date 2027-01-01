<!--
  @component
  The port roles editor shared by the setup wizard's Port roles step (#24) and the LAN screen (#43): the rear
  panel (link, speed, "You are here"), the role of the picked port (Internet, Backup internet, Home, Guests,
  Smart home, TV box with a provider that has a TV service, Off), the networks that result and the DSA / bridge-VLAN mapping. One Internet and one Backup
  port at most (the other one swaps). Giving the browser's port a role that cuts this page off asks first,
  and Off is not offered there. Phones get one row per port with the roles under it. The caller loads the
  ports, keeps `roles` and checks them (wizard.validate or ports.setRoles); `issues` shows what it found.
  In switch mode (#401) there is no Internet port but a trunk role, and with many ports phones get the panel too.
-->
<script lang="ts">
  import type { PortInfo, PortRole, PortRoles, TvService, WizardIssue } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import PortPanel, { DENSE, ROLE_ICON, type Port } from '$lib/components/PortPanel.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import TvBox from './TvBox.svelte';
  import { linkSpeed } from '$lib/units';
  import { onMount } from 'svelte';
  import {
    ROLES,
    SWITCH_ROLES,
    assignRole,
    cutsConnection,
    isHome,
    issueMessage,
    mapping,
    networks,
    panelPort,
    portName,
    portSummary,
    switchMapping,
  } from './roles';

  interface Props {
    ports: PortInfo[];
    roles: PortRoles;
    /** The board's suggested layout ("Reset to suggested roles"). */
    suggested: PortRoles;
    /** Router model for the panel caption. */
    model?: string;
    /** Problems the router found; cleared on the next edit. */
    issues?: WizardIssue[];
    /** Id of the issues banner, so the caller can move focus to it. */
    issuesId?: string;
    /** The picked port (desktop) and the open port row (phone). */
    selected?: string;
    expanded?: string;
    /** Text of the "No port is set to Internet" note (the wizard's mentions the next step). */
    noWanText?: string;
    /** Switch mode (#401). */
    isSwitch?: boolean;
    /** The provider with a TV service (#425), when there is one: the TV box role is offered. */
    tv?: TvService['provider'];
    /** Serial number of the provider's own router, for the TV box. */
    serial?: string;
  }

  let {
    ports,
    roles = $bindable(),
    suggested,
    model = '',
    issues = $bindable([]),
    issuesId,
    selected = $bindable(),
    expanded = $bindable(),
    noWanText,
    isSwitch = false,
    tv,
    serial = $bindable(''),
  }: Props = $props();

  const PHONE = '(max-width: 639.98px)';
  const uid = $props.id();

  let phone = $state(typeof matchMedia === 'function' && matchMedia(PHONE).matches);
  /** A role for the browser's port, waiting for the user to confirm. */
  let confirm: { device: string; role: PortRole } | undefined = $state();
  let note = $state('');

  // svelte-ignore state_referenced_locally
  selected ??= ports[0]?.device;

  const byDevice = $derived(new Map(ports.map((p) => [p.device, p])));
  const here = $derived(ports.find((p) => p.is_request_port));
  const roleOf = (p: PortInfo): PortRole => roles[p.device] ?? p.role;
  const current = $derived(selected ? byDevice.get(selected) : undefined);
  const noWan = $derived(!isSwitch && !ports.some((p) => roleOf(p) === 'wan'));
  const hasTv = $derived(!isSwitch && ports.some((p) => roleOf(p) === 'tv')); // #425
  const roleList = $derived(isSwitch ? SWITCH_ROLES : tv || hasTv ? ROLES : ROLES.filter((r) => r !== 'tv'));
  const serialIssue = $derived(issues.find((i) => i.field === 'ports.tv.serial'));
  const rows = $derived(networks(ports, roles, roleList));
  const details = $derived((isSwitch ? switchMapping : mapping)(ports, roles));
  const many = $derived(ports.length > DENSE);
  const noTrunk = $derived(
    isSwitch &&
      ports.some((p) => ['guest', 'iot'].includes(roleOf(p))) &&
      !ports.some((p) => roleOf(p) === 'trunk'),
  );
  /** The main router's port leaves Home: the switch would lose its router. */
  const uplinkCut = $derived(
    isSwitch ? ports.find((p) => p.uplink && !p.is_request_port && !isHome(roleOf(p))) : undefined,
  );
  const panel = $derived<Port[]>(
    ports.map((p) => ({ ...panelPort(p, roleOf(p)), selected: p.device === selected })),
  );
  /** What changes for the picked port, when it leaves its current role. */
  const change = $derived.by(() => {
    const p = current;
    if (!p || p.is_request_port) return undefined;
    const r = roleOf(p);
    if (r === p.role || isHome(r) || p === uplinkCut) return undefined;
    const who =
      p.devices > 0
        ? t(p.devices === 1 ? 'setup.ports.who.device' : 'setup.ports.who.devices', { count: p.devices })
        : t('setup.ports.who.any');
    const kind = r === 'wan2' ? 'wan' : r;
    return {
      title: t(`setup.ports.change.${kind}.title`, { label: p.label }),
      body: t(`setup.ports.change.${kind}.body`, { who }),
    };
  });

  onMount(() => {
    if (typeof matchMedia !== 'function') return;
    const mq = matchMedia(PHONE);
    const onMq = () => (phone = mq.matches);
    mq.addEventListener('change', onMq);
    return () => mq.removeEventListener('change', onMq);
  });

  function pick(device: string, role: PortRole) {
    const p = byDevice.get(device);
    if (!p || roleOf(p) === role) return;
    if (cutsConnection(p, role)) {
      if (role === 'off') return;
      if (isHome(roleOf(p))) {
        confirm = { device, role };
        return;
      }
    }
    set(device, role);
  }

  function set(device: string, role: PortRole) {
    const r = assignRole(roles, device, role);
    roles = r.roles;
    issues = [];
    const other = r.swapped ? byDevice.get(r.swapped) : undefined;
    note = other
      ? t('setup.ports.swapped', {
          label: other.label,
          role: t(`setup.ports.role.${r.roles[other.device]}`),
          from: t(`setup.ports.role.${role}`),
        })
      : '';
  }

  function reset() {
    const next: PortRoles = {};
    for (const p of ports) {
      const s = suggested[p.device] ?? p.suggested;
      next[p.device] = cutsConnection(p, s) ? roleOf(p) : s;
    }
    roles = next;
    issues = [];
    note = t(isSwitch ? 'setup.ports.resetHomeDone' : 'setup.ports.resetDone');
  }

  function selectPort(p: Port) {
    selected = ports.find((x) => x.label === p.label)?.device;
  }

  /** Arrow keys move between the role choices; Space or Enter picks one. */
  function onRoleKey(e: KeyboardEvent) {
    const by = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[e.key];
    const first = e.key === 'Home';
    const last = e.key === 'End';
    if (!by && !first && !last) return;
    e.preventDefault();
    const radios = [
      ...(e.currentTarget as HTMLElement).querySelectorAll<HTMLButtonElement>('[role="radio"]'),
    ];
    const i = radios.indexOf(document.activeElement as HTMLButtonElement);
    const n = first ? 0 : last ? radios.length - 1 : (i + by! + radios.length) % radios.length;
    radios[n]?.focus();
  }

  const roleTitle = (r: PortRole) => t(`setup.ports.role.${r}`);
  const offBlocked = (p: PortInfo, r: PortRole) => r === 'off' && p.is_request_port;
</script>

{#snippet choices(p: PortInfo, compact: boolean)}
  <div
    class={compact ? 'm-roles' : 'roles'}
    role="radiogroup"
    aria-labelledby="{uid}-pick-{p.device}"
    style:--n={roleList.length}
    tabindex="-1"
    onkeydown={onRoleKey}
  >
    {#each roleList as r (r)}
      {const on = $derived(roleOf(p) === r)}
      {const blocked = $derived(offBlocked(p, r))}
      <button
        type="button"
        role="radio"
        class={compact ? 'm-role' : 'choice'}
        aria-checked={on}
        aria-disabled={blocked || undefined}
        aria-describedby={blocked ? `${uid}-off-${p.device}` : undefined}
        tabindex={on ? 0 : -1}
        onclick={() => pick(p.device, r)}
      >
        {#if compact}
          <span class={['m-ico', r]} aria-hidden="true"><Icon name={ROLE_ICON[r]} size={18} /></span>
          <span class="m-label">{t(`setup.ports.role.${r}.short`)}</span>
        {:else}
          <span class="ico" aria-hidden="true"><Icon name={ROLE_ICON[r]} size={22} /></span>
          <span class="title">{roleTitle(r)}</span>
          <span aria-hidden="true"><RoleTag role={r}>{t(`setup.ports.tag.${r}`)}</RoleTag></span>
          <span class="sub" id={blocked ? `${uid}-off-${p.device}` : undefined}>
            {blocked ? t('setup.ports.offHere') : t(`setup.ports.role.${r}.hint`)}
          </span>
        {/if}
      </button>
    {/each}
  </div>
  {#if compact && p.is_request_port}
    <p class="m-off" id="{uid}-off-{p.device}">{t('setup.ports.offHere')}</p>
  {/if}
{/snippet}

<div class="step">
  {#if issues.length}
    <div class="issues" id={issuesId} tabindex="-1">
      <Banner tone="danger" title={t('setup.ports.error.title')}>
        <ul>
          {#each issues as i (i.field + i.code)}<li>{issueMessage(i, ports)}</li>{/each}
        </ul>
      </Banner>
    </div>
  {/if}

  {#if here && !isHome(roleOf(here))}
    <Banner tone="warning" title={t('setup.ports.cut.title', { label: here.label })}>
      {t('setup.ports.cut.body', { role: roleTitle(roleOf(here)) })}
      {#snippet actions()}
        <Button onclick={() => set(here.device, 'lan')}>{t('setup.ports.cut.undo')}</Button>
      {/snippet}
    </Banner>
  {:else if phone && here}
    <Banner tone="warning">{t('setup.ports.here.phone', { label: here.label })}</Banner>
  {/if}

  {#if phone && !many}
    <ul class="m-list" aria-label={t('ports.label')}>
      {#each ports as p (p.device)}
        {const open = $derived(expanded === p.device)}
        {const r = $derived(roleOf(p))}
        <li>
          <button
            type="button"
            class="m-port"
            aria-expanded={open}
            aria-controls="{uid}-m-{p.device}"
            onclick={() => {
              expanded = open ? undefined : p.device;
              selected = p.device;
            }}
          >
            <span class={['m-sock', r, !p.carrier && 'down']} aria-hidden="true"><i></i><i></i></span>
            <span class="m-txt">
              <strong id="{uid}-pick-{p.device}">
                {t('setup.ports.pick', { label: p.label, name: portName(p) })}
              </strong>
              <span class="m-sub">
                {[
                  p.carrier ? linkSpeed(p.speed) || t('ports.linkUp') : t('ports.noLink'),
                  p.devices > 0 && p.name
                    ? t(p.devices === 1 ? 'setup.ports.device' : 'setup.ports.devices', {
                        count: p.devices,
                      })
                    : '',
                  p.is_request_port ? t('setup.ports.here.short') : '',
                ]
                  .filter(Boolean)
                  .join(' · ')}
              </span>
            </span>
            <RoleTag role={r}>{t(`setup.ports.tag.${r}`)}</RoleTag>
            <span class="m-chev" aria-hidden="true"><Icon name="chevron-right" size={18} /></span>
          </button>
          {#if open}
            <div class="m-open" id="{uid}-m-{p.device}">{@render choices(p, true)}</div>
          {/if}
        </li>
      {/each}
    </ul>
  {:else}
    <div class={['top', many && 'many']}>
      <section class="panel" aria-label={t('setup.ports.panel')}>
        <PortPanel
          ports={panel}
          onSelect={selectPort}
          caption={model ? t('setup.ports.caption', { model }) : t('setup.ports.captionPlain')}
          label={t('setup.ports.panelLabel')}
        />
        {#if !here || (isHome(roleOf(here)) && !phone)}
          <p class="line">
            <Icon name="info" size={16} />
            <span>
              {here ? t('setup.ports.here.keeps', { label: here.label }) : t('setup.ports.here.unknown')}
            </span>
          </p>
        {/if}
      </section>
      {#if !phone}{@render summary()}{/if}
    </div>

    {#if current}
      <section class="pick" aria-labelledby="{uid}-pick-{current.device}">
        <div class="pick-head">
          <h2 class="text-heading" id="{uid}-pick-{current.device}">
            {t('setup.ports.pick', { label: current.label, name: portSummary(current) })}
          </h2>
          {#if !phone}
            <Button variant="ghost" size="sm" icon="refresh" onclick={reset}>
              {t(isSwitch ? 'setup.ports.resetHome' : 'setup.ports.reset')}
            </Button>
          {/if}
        </div>
        {@render choices(current, phone)}
        {#if !isSwitch}<p class="foot">{t('setup.ports.anyWan')}</p>{/if}
      </section>
    {/if}
  {/if}

  <p class="sr-only" aria-live="polite">{note}</p>
  {#if note}<p class="note">{note}</p>{/if}

  {#if change}
    <Banner tone="warning" title={change.title}>{change.body}</Banner>
  {/if}
  {#if hasTv && tv}
    <TvBox provider={tv} bind:serial error={serialIssue && issueMessage(serialIssue, ports)} />
  {/if}
  {#if uplinkCut}
    <Banner tone="danger" title={t('setup.ports.uplinkCut.title', { label: uplinkCut.label })}>
      {t('setup.ports.uplinkCut.body', { role: roleTitle(roleOf(uplinkCut)) })}
      {#snippet actions()}
        <Button onclick={() => uplinkCut && set(uplinkCut.device, 'trunk')}>
          {t('setup.ports.uplinkCut.undo')}
        </Button>
      {/snippet}
    </Banner>
  {/if}
  {#if noTrunk}
    <Banner tone="warning" title={t('setup.ports.noTrunk.title')}>{t('setup.ports.noTrunk.body')}</Banner>
  {/if}
  {#if noWan}
    <Banner tone="info" title={t('setup.ports.noWan.title')}>
      {noWanText ?? t('setup.ports.noWan.body')}
    </Banner>
  {/if}

  {#if phone}
    {@render summary()}
    <div class="m-reset">
      <Button size="lg" icon="refresh" onclick={reset}>
        {t(isSwitch ? 'setup.ports.resetHome' : 'setup.ports.reset')}
      </Button>
    </div>
  {/if}

  <details class="adv">
    <summary>{t('setup.ports.advanced')}</summary>
    <pre class="mono">{details}</pre>
  </details>
</div>

{#snippet summary()}
  <section class="panel nets" aria-labelledby="{uid}-nets">
    <h2 class="text-heading" id="{uid}-nets">{t('setup.ports.nets')}</h2>
    <ul>
      {#each rows as n (n.role)}
        <li>
          <span class="tag"><RoleTag role={n.role}>{t(`setup.ports.tag.${n.role}`)}</RoleTag></span>
          <strong>{t(`setup.ports.net.${n.role}`)}</strong>
          <span class={['num', n.changed && 'changed']}>{n.ports}</span>
        </li>
      {/each}
    </ul>
  </section>
{/snippet}

<Modal
  open={!!confirm}
  icon="alert"
  title={confirm ? t('setup.ports.confirm.title', { label: byDevice.get(confirm.device)?.label ?? '' }) : ''}
  description={confirm ? t('setup.ports.confirm.body', { role: roleTitle(confirm.role) }) : undefined}
  onClose={() => (confirm = undefined)}
>
  {#snippet footer()}
    <Button onclick={() => (confirm = undefined)}>{t('setup.ports.confirm.keep')}</Button>
    <Button
      variant="danger"
      onclick={() => {
        if (confirm) set(confirm.device, confirm.role);
        confirm = undefined;
      }}
    >
      {confirm ? t('setup.ports.confirm.go', { role: roleTitle(confirm.role) }) : ''}
    </Button>
  {/snippet}
</Modal>

<style>
  .step {
    display: flex;
    flex-direction: column;
    gap: 20px;
    min-width: 0;
  }
  .issues {
    outline: none;
  }
  .issues ul {
    margin: 4px 0 0;
    padding-left: 18px;
  }
  .top {
    display: grid;
    grid-template-columns: minmax(0, 8fr) minmax(0, 4fr);
    gap: 16px;
    align-items: stretch;
  }
  .top.many {
    grid-template-columns: minmax(0, 1fr);
  }
  .panel {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    padding: 20px;
    display: flex;
    flex-direction: column;
    gap: 12px;
    min-width: 0;
  }
  .line {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: 0;
    font-size: 13px;
    line-height: 18px;
    color: var(--ink-muted);
  }
  .nets {
    padding: 16px 18px;
    gap: 4px;
  }
  .nets h2 {
    margin: 0 0 6px;
  }
  .nets ul {
    margin: 0;
    padding: 0;
    list-style: none;
  }
  .nets li {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 7px 0;
    border-bottom: 1px solid var(--border);
    font-size: 13px;
    line-height: 18px;
  }
  .nets li:last-child {
    border-bottom: 0;
  }
  .tag {
    width: 64px;
    flex-shrink: 0;
  }
  .nets strong {
    flex: 1;
    min-width: 0;
  }
  .num {
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
    text-align: right;
  }
  .num.changed {
    color: var(--ink);
    font-weight: 600;
  }
  .pick {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .pick-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    flex-wrap: wrap;
  }
  .pick-head h2 {
    margin: 0;
  }
  .roles {
    display: grid;
    grid-template-columns: repeat(var(--n, 6), minmax(0, 1fr));
    gap: 10px;
    outline: none;
  }
  .choice {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 8px;
    min-width: 0;
    text-align: left;
    font: inherit;
    color: var(--ink);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    padding: 14px;
    cursor: pointer;
  }
  .choice:hover {
    border-color: var(--border-strong);
  }
  .choice:focus-visible,
  .m-role:focus-visible,
  .m-port:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .choice[aria-checked='true'] {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    padding: 13px;
  }
  .choice[aria-disabled='true'],
  .m-role[aria-disabled='true'] {
    cursor: not-allowed;
    opacity: 0.6;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .choice[aria-checked='true'] .ico {
    background: var(--accent);
    color: var(--on-accent);
  }
  .title {
    font-weight: 700;
    font-size: 14px;
    line-height: 20px;
  }
  .sub {
    color: var(--ink-muted);
    font-size: 12px;
    line-height: 16px;
  }
  .foot,
  .note {
    margin: 0;
    font-size: 12px;
    line-height: 17px;
    color: var(--ink-muted);
  }
  .note {
    font-size: 13px;
    color: var(--ink);
  }
  .adv {
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    padding: 0 14px;
  }
  .adv summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
    padding: 0;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
  .adv summary:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .adv pre {
    margin: 0 0 12px;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-sm);
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    font-family: var(--font-mono, ui-monospace, monospace);
    font-size: 12px;
    line-height: 18px;
  }

  /* Phone (M-Wizard): one row per port, the roles open under it. */
  .m-list {
    margin: 0;
    padding: 0;
    list-style: none;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    overflow: hidden;
  }
  .m-port {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    min-height: 56px;
    box-sizing: border-box;
    padding: 0 12px;
    text-align: left;
    font: inherit;
    color: var(--ink);
    background: var(--surface);
    border: 0;
    border-bottom: 1px solid var(--border);
    cursor: pointer;
  }
  .m-list li:last-child .m-port[aria-expanded='false'] {
    border-bottom: 0;
  }
  .m-port[aria-expanded='true'] {
    background: var(--accent-tint);
    border-bottom-color: transparent;
  }
  .m-port[aria-expanded='true'] .m-chev {
    transform: rotate(90deg);
    color: var(--accent-ink);
  }
  .m-sock {
    width: 30px;
    height: 24px;
    box-sizing: border-box;
    border-radius: 5px;
    background: var(--socket);
    border: 2px solid var(--role-off);
    flex-shrink: 0;
    display: flex;
    justify-content: space-between;
    padding: 3px;
  }
  .m-sock i {
    width: 5px;
    height: 5px;
    border-radius: 9px;
    background: var(--led-up);
  }
  .m-sock.down i {
    background: var(--led-off);
  }
  .m-txt {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .m-txt strong {
    font-size: 14px;
    line-height: 20px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .m-sub {
    color: var(--ink-muted);
    font-size: 12px;
    line-height: 16px;
    font-variant-numeric: tabular-nums;
  }
  .m-chev {
    display: inline-flex;
    color: var(--ink-muted);
  }
  .m-open {
    padding: 4px 12px 14px;
    background: var(--accent-tint);
    border-bottom: 1px solid var(--border);
  }
  .m-roles {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 8px;
    outline: none;
  }
  .m-role {
    display: flex;
    align-items: center;
    gap: 10px;
    min-height: 52px;
    box-sizing: border-box;
    padding: 0 10px;
    font: inherit;
    font-size: 14px;
    font-weight: 600;
    color: var(--ink);
    text-align: left;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    cursor: pointer;
    min-width: 0;
  }
  .m-role[aria-checked='true'] {
    border: 2px solid var(--accent);
    padding: 0 9px;
    color: var(--accent-ink);
  }
  .m-ico {
    width: 30px;
    height: 30px;
    border-radius: 9px;
    display: flex;
    align-items: center;
    justify-content: center;
    color: var(--on-role);
    flex-shrink: 0;
  }
  .m-off {
    margin: 8px 0 0;
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .m-reset {
    display: grid;
  }
  .m-label {
    min-width: 0;
  }
  .trunk,
  .wan {
    background: var(--role-wan);
  }
  .wan2 {
    background: var(--role-wan2);
  }
  .lan {
    background: var(--role-lan);
  }
  .guest {
    background: var(--role-guest);
  }
  .iot {
    background: var(--role-iot);
  }
  .tv {
    background: var(--role-tv);
  }
  .off {
    background: var(--role-off);
  }
  .m-sock.wan {
    background: var(--socket);
    border-color: var(--role-wan);
  }
  .m-sock.wan2 {
    background: var(--socket);
    border-color: var(--role-wan2);
  }
  .m-sock.lan {
    background: var(--socket);
    border-color: var(--role-lan);
  }
  .m-sock.guest {
    background: var(--socket);
    border-color: var(--role-guest);
  }
  .m-sock.iot {
    background: var(--socket);
    border-color: var(--role-iot);
  }
  .m-sock.tv {
    background: var(--socket);
    border-color: var(--role-tv);
  }
  .m-sock.off {
    background: var(--socket);
    border-color: var(--role-off);
  }

  @media (max-width: 1199.98px) {
    .roles {
      grid-template-columns: repeat(3, minmax(0, 1fr));
    }
  }
  /* A switch's panel on a phone needs the whole width. */
  @media (max-width: 639.98px) {
    .many .panel {
      padding: 0;
      border: 0;
      box-shadow: none;
      background: none;
    }
  }
  @media (max-width: 899.98px) {
    .top {
      grid-template-columns: minmax(0, 1fr);
    }
  }
</style>
