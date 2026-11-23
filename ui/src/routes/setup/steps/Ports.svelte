<!--
  Step 3, Port roles (#24, boards W3-PortRoles and M-Wizard): the rear panel from `ports.list` (link, speed,
  "You are here"), the role of the picked port (Internet, Backup internet, Home, Guests, Smart home, Off), the
  networks that result and the DSA / bridge-VLAN mapping. Any port can be Internet (boards without a WAN
  label); one Internet and one Backup port at most (the other one swaps). Giving the browser's port a role
  that cuts this page off asks first, and Off is not offered there. Checked by `wizard.validate` on Next.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import {
    backend,
    type PortInfo,
    type PortRole,
    type PortRoles,
    type WizardIssue,
    type WizardPlan,
  } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import PortPanel, { type Port } from '$lib/components/PortPanel.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import type { StepProps } from '../steps';
  import {
    ROLES,
    ROLE_ICON,
    assignRole,
    cutsConnection,
    issueMessage,
    mapping,
    networks,
    portIssues,
    portName,
    portSummary,
    speedLabel,
  } from '../ports/roles';

  interface Section {
    roles: PortRoles;
  }

  let { draft, onChange, onValid, registerNext }: StepProps<Section> = $props();

  const PHONE = '(max-width: 639.98px)';
  const POLL_MS = 5000;
  const uid = $props.id();

  let phone = $state(typeof matchMedia === 'function' && matchMedia(PHONE).matches);
  let ports: PortInfo[] | undefined = $state();
  // svelte-ignore state_referenced_locally
  let roles: PortRoles | undefined = $state(draft ? { ...draft.roles } : undefined);
  let suggested: PortRoles = $state({});
  let model = $state('');
  let base: WizardPlan | null = null;
  let failed = $state(false);
  let selected: string | undefined = $state();
  /** Phone: the port whose roles are open. */
  let expanded: string | undefined = $state();
  /** A role for the browser's port, waiting for the user to confirm. */
  let confirm: { device: string; role: PortRole } | undefined = $state();
  let note = $state('');
  let issues: WizardIssue[] = $state([]);

  const byDevice = $derived(new Map((ports ?? []).map((p) => [p.device, p])));
  const here = $derived(ports?.find((p) => p.is_request_port));
  const roleOf = (p: PortInfo): PortRole => roles?.[p.device] ?? p.role;
  const current = $derived(selected ? byDevice.get(selected) : undefined);
  const valid = $derived(!!ports && !!roles && !(here && roleOf(here) === 'off'));
  const noWan = $derived(!!ports && !ports.some((p) => roleOf(p) === 'wan'));
  const rows = $derived(ports && roles ? networks(ports, roles) : []);
  const details = $derived(ports && roles ? mapping(ports, roles) : '');
  const panel = $derived<Port[]>(
    (ports ?? []).map((p) => ({
      label: p.label,
      role: roleOf(p),
      link: p.carrier ? 'up' : 'down',
      speed: speedLabel(p.speed),
      here: p.is_request_port,
      selected: p.device === selected,
    })),
  );
  /** What changes for the picked port, when it leaves its current role. */
  const change = $derived.by(() => {
    const p = current;
    if (!p || p.is_request_port) return undefined;
    const r = roleOf(p);
    if (r === p.role || r === 'lan') return undefined;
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

  function seed(list: PortInfo[], now: PortRoles) {
    const start: PortRoles = {};
    for (const p of list) start[p.device] = roles?.[p.device] ?? now[p.device] ?? p.role;
    roles = start;
    selected ??= list[0]?.device;
  }

  async function load() {
    failed = false;
    const [lr, rr] = await Promise.all([backend.ports.list(), backend.ports.getRoles()]);
    if (!lr.ok || !rr.ok) {
      failed = true;
      return;
    }
    suggested = rr.data.suggested;
    seed(lr.data, rr.data.roles);
    ports = lr.data;
  }

  onMount(() => {
    void load();
    void backend.wizard.defaults().then((r) => (base = r.ok ? r.data : null));
    void backend.system.board().then((r) => (model = r.ok ? r.data.model : ''));
    // Link state and speed follow the cables while the step is open.
    const timer = setInterval(() => {
      if (!ports) return;
      void backend.ports.list().then((r) => {
        if (r.ok && r.data.length === ports?.length) ports = r.data;
      });
    }, POLL_MS);
    registerNext(next);
    let mq: MediaQueryList | undefined;
    const onMq = () => (phone = !!mq?.matches);
    if (typeof matchMedia === 'function') {
      mq = matchMedia(PHONE);
      mq.addEventListener('change', onMq);
    }
    return () => {
      clearInterval(timer);
      mq?.removeEventListener('change', onMq);
      registerNext(null);
    };
  });

  // untrack: saving the draft reads all of it (JSON), which must not make these effects depend on it.
  $effect(() => {
    const r = roles && $state.snapshot(roles);
    if (r && ports) untrack(() => onChange({ roles: r }));
  });
  $effect(() => {
    const ok = valid;
    untrack(() => onValid(ok));
  });

  function pick(device: string, role: PortRole) {
    if (!roles) return;
    const p = byDevice.get(device);
    if (!p || roleOf(p) === role) return;
    if (cutsConnection(p, role)) {
      if (role === 'off') return;
      if (roleOf(p) === 'lan') {
        confirm = { device, role };
        return;
      }
    }
    set(device, role);
  }

  function set(device: string, role: PortRole) {
    if (!roles) return;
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
    if (!ports) return;
    const next: PortRoles = {};
    for (const p of ports) {
      const s = suggested[p.device] ?? p.suggested;
      next[p.device] = cutsConnection(p, s) ? roleOf(p) : s;
    }
    roles = next;
    issues = [];
    note = t('setup.ports.resetDone');
  }

  function selectPort(p: Port) {
    selected = ports?.find((x) => x.label === p.label)?.device;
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

  async function next(): Promise<boolean> {
    if (!roles || !ports) return false;
    const found = await portIssues(base, { ports: { roles: $state.snapshot(roles) } });
    issues = found;
    if (!found.length) return true;
    const dev = /^ports\.roles\.(.+)$/.exec(found[0]!.field)?.[1];
    if (dev && byDevice.has(dev)) {
      selected = dev;
      expanded = dev;
    }
    await tick();
    document.getElementById(`${uid}-issues`)?.focus();
    return false;
  }

  const roleTitle = (r: PortRole) => t(`setup.ports.role.${r}`);
  const offBlocked = (p: PortInfo, r: PortRole) => r === 'off' && p.is_request_port;
</script>

{#snippet choices(p: PortInfo, compact: boolean)}
  <div
    class={compact ? 'm-roles' : 'roles'}
    role="radiogroup"
    aria-labelledby="{uid}-pick-{p.device}"
    tabindex="-1"
    onkeydown={onRoleKey}
  >
    {#each ROLES as r (r)}
      {@const on = roleOf(p) === r}
      {@const blocked = offBlocked(p, r)}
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

{#if failed}
  <Banner tone="danger" title={t('setup.ports.loadFailed')}>
    {#snippet actions()}
      <Button icon="refresh" onclick={() => void load()}>{t('common.retry')}</Button>
    {/snippet}
  </Banner>
{:else if !ports || !roles}
  <Skeleton lines={5} announce />
{:else}
  <div class="step">
    {#if issues.length}
      <div class="issues" id="{uid}-issues" tabindex="-1">
        <Banner tone="danger" title={t('setup.ports.error.title')}>
          <ul>
            {#each issues as i (i.field + i.code)}<li>{issueMessage(i, ports)}</li>{/each}
          </ul>
        </Banner>
      </div>
    {/if}

    {#if here && roleOf(here) !== 'lan'}
      <Banner tone="warning" title={t('setup.ports.cut.title', { label: here.label })}>
        {t('setup.ports.cut.body', { role: roleTitle(roleOf(here)) })}
        {#snippet actions()}
          <Button onclick={() => set(here.device, 'lan')}>{t('setup.ports.cut.undo')}</Button>
        {/snippet}
      </Banner>
    {:else if phone && here}
      <Banner tone="warning">{t('setup.ports.here.phone', { label: here.label })}</Banner>
    {/if}

    {#if phone}
      <ul class="m-list" aria-label={t('ports.label')}>
        {#each ports as p (p.device)}
          {@const open = expanded === p.device}
          {@const r = roleOf(p)}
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
                    p.carrier ? speedLabel(p.speed) || t('ports.linkUp') : t('ports.noLink'),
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
      <div class="top">
        <section class="panel" aria-label={t('setup.ports.panel')}>
          <PortPanel
            ports={panel}
            onSelect={selectPort}
            caption={model ? t('setup.ports.caption', { model }) : t('setup.ports.captionPlain')}
            label={t('setup.ports.panelLabel')}
          />
          {#if !here || roleOf(here) === 'lan'}
            <p class="line">
              <Icon name="info" size={16} />
              <span>
                {here ? t('setup.ports.here.keeps', { label: here.label }) : t('setup.ports.here.unknown')}
              </span>
            </p>
          {/if}
        </section>
        {@render summary()}
      </div>

      {#if current}
        <section class="pick" aria-labelledby="{uid}-pick-{current.device}">
          <div class="pick-head">
            <h2 class="text-heading" id="{uid}-pick-{current.device}">
              {t('setup.ports.pick', { label: current.label, name: portSummary(current) })}
            </h2>
            <Button variant="ghost" size="sm" icon="refresh" onclick={reset}>{t('setup.ports.reset')}</Button>
          </div>
          {@render choices(current, false)}
          <p class="foot">{t('setup.ports.anyWan')}</p>
        </section>
      {/if}
    {/if}

    <p class="sr-only" aria-live="polite">{note}</p>
    {#if note}<p class="note">{note}</p>{/if}

    {#if change}
      <Banner tone="warning" title={change.title}>{change.body}</Banner>
    {/if}
    {#if noWan}
      <Banner tone="info" title={t('setup.ports.noWan.title')}>{t('setup.ports.noWan.body')}</Banner>
    {/if}

    {#if phone}
      {@render summary()}
      <div class="m-reset">
        <Button size="lg" icon="refresh" onclick={reset}>{t('setup.ports.reset')}</Button>
      </div>
    {/if}

    <details class="adv">
      <summary>{t('setup.ports.advanced')}</summary>
      <pre class="mono">{details}</pre>
    </details>
  </div>
{/if}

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
    grid-template-columns: repeat(6, minmax(0, 1fr));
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
  .m-sock.off {
    background: var(--socket);
    border-color: var(--role-off);
  }

  @media (max-width: 1199.98px) {
    .roles {
      grid-template-columns: repeat(3, minmax(0, 1fr));
    }
  }
  @media (max-width: 899.98px) {
    .top {
      grid-template-columns: minmax(0, 1fr);
    }
  }
</style>
