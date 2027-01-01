<!--
  Step 4, Internet (#26, board W4): how this router reaches the internet. One connection, two (dual WAN,
  suggested when Port roles gave two internet ports), or an upstream Wi-Fi. Per wired uplink: DHCP, PPPoE
  (+ VLAN ID), static IP, or 4G when a modem is detected, with what answered when the router probed the port
  (`wan.detect`). In "Two connections" mode Next first opens a second page, Dual WAN details (#27, W4b:
  `DualDetails`), with its own heading through `setView`; Back returns to the first page. Checked by
  `wizard.validate` on Next.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import {
    backend,
    type ModemInfo,
    type PortInfo,
    type PortRoles,
    type WanStatus,
    type WizardDual,
    type WizardInternet,
    type WizardPlan,
    type WizardUplink,
    type WizardWwan,
  } from '$api';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { features } from '$lib/states/features.svelte';
  import { setSection, wizard } from '../draft.svelte';
  import { rolesForMode, tvProvider } from '../ports/roles'; // switch mode (#401), TV box port (#425)
  import type { StepProps } from '../steps';
  import {
    WIRED,
    cleanUplink,
    defaultDual,
    dualFor,
    internetErrors,
    internetIssues,
    issueMessage,
    needs,
    preview,
    probeCache,
    suggestMode,
    uplinkPorts,
    type InternetChoice,
    type InternetErrors,
    type Probe,
    type WiredId,
  } from '../internet/plan';
  import DualDetails from '../internet/DualDetails.svelte';
  import Uplink from '../internet/Uplink.svelte';
  import WwanPicker from '../internet/WwanPicker.svelte';
  import ModeChoice from '$lib/bridge/ModeChoice.svelte'; // bridge mode (#232)
  import SatelliteForm from '$lib/mesh/SatelliteForm.svelte'; // mesh (#250)
  import { carriesSide } from '$lib/mesh/mesh';
  import { tunnelFeature } from '$lib/uplink/uplink'; // Free (#425)
  import type { MeshSatellitePlan } from '$api';

  let { draft, onChange, onValid, goTo, registerNext, setView }: StepProps<WizardInternet> = $props();

  const CHOICES: { id: InternetChoice; icon: IconName }[] = [
    { id: 'single', icon: 'internet' },
    { id: 'dual', icon: 'backup' },
    { id: 'wwan', icon: 'wifi' },
    { id: 'satellite', icon: 'mesh' }, // mesh (#250)
    { id: 'ap', icon: 'lan' }, // access point mode (#345)
  ];
  const uid = $props.id();

  let loaded = $state(false);
  let choice = $state<InternetChoice>('single');
  let suggested = $state<WizardInternet['mode']>('single');
  let store: Record<WiredId, WizardUplink> = $state({
    wan: { interface: 'wan', proto: 'dhcp' },
    wan2: { interface: 'wan2', proto: 'dhcp' },
  });
  let dual: WizardDual | undefined = $state();
  let wwan: WizardWwan | undefined = $state();
  /** bridge mode (#232): Wi-Fi only, relayed to the LAN ports (the box's network) instead of routed. */
  let bridged = $state(false);
  /** mesh (#250): a satellite of another Orbo router. */
  let sat = $state<MeshSatellitePlan>({ code: '', backhaul: 'wireless' });
  /** Access point mode (#353): the cable brings the main router's Guest and Smart home networks. */
  let side = $state(false);
  let roles: PortRoles = $state({});
  let ports: PortInfo[] = $state([]);
  let modems: ModemInfo[] = $state([]);
  let live: WanStatus[] = $state([]);
  /** Orange logins whose password the router has (#425). */
  let saved: Partial<Record<WiredId, string>> = $state({});
  /** 1: the connections; 2: Dual WAN details (two connections only). */
  let page = $state<1 | 2>(1);
  let probes: Partial<Record<WiredId, Probe>> = $state({});
  let base: WizardPlan | null = null;
  let server: InternetErrors = $state({});
  let touched: Record<string, boolean> = $state({});
  let showErrors = $state(false);

  const mode = $derived<WizardInternet['mode']>(choice);
  const byRole = $derived(uplinkPorts(roles, ports));
  const section = $derived.by((): WizardInternet => {
    const v: WizardInternet = { mode, uplinks: needs(mode).map((id) => cleanUplink(store[id])) };
    const backup = mode === 'dual' && !!wwan?.backup;
    if (mode === 'dual') v.dual = dualFor(dual ?? defaultDual(), backup);
    if (mode === 'wwan' && wwan) {
      const { bridge: _b, ...w } = wwan;
      v.wwan = { ...w, backup: false, ...(bridged ? { bridge: true } : {}) };
    }
    if (backup) v.wwan = wwan;
    if (mode === 'satellite') v.satellite = { code: sat.code.trim(), backhaul: sat.backhaul }; // mesh (#250)
    if (mode === 'ap' && side) v.ap = { side };
    return v;
  });
  const tvFrom = $derived(tvProvider(section)); // TV box port (#425)

  /** Fields of the Dual WAN details page: checked there, not on the first page. */
  const onPage2 = (f: string) =>
    f.startsWith('internet.dual') || (mode === 'dual' && f.startsWith('internet.wwan'));
  const allErrors = $derived(loaded ? internetErrors(section, roles, saved) : {});
  const errors = $derived(
    page === 2 ? allErrors : Object.fromEntries(Object.entries(allErrors).filter(([f]) => !onPage2(f))),
  );
  // router packages (#403): installed after the setup, once there is Internet.
  $effect(() => void features.ensure());
  const mwan3Missing = $derived(features.get('mwan3')?.installed === false);
  // bridge mode (#232): relayd must be installed first (the choice shows its install card).
  const relaydMissing = $derived(mode === 'wwan' && bridged && features.get('relayd')?.installed === false);
  // mesh (#250): a Wi-Fi backhaul needs the mesh Wi-Fi package first (the form shows its install card).
  const meshMissing = $derived(
    mode === 'satellite' &&
      sat.backhaul === 'wireless' &&
      (features.get('mesh')?.installed === false ||
        (carriesSide(sat) && features.get('vxlan')?.installed === false)), // #367
  );
  // Free (#425): what makes the IPv4 tunnel, while the box still gives Internet (the fields show the install card).
  const tunnelMissing = $derived(
    (section.uplinks ?? []).some((u) => {
      const f = tunnelFeature(u);
      return !!f && features.get(f)?.installed === false;
    }),
  );
  const valid = $derived(
    loaded && Object.keys(errors).length === 0 && !relaydMissing && !meshMissing && !tunnelMissing,
  );
  const missing = $derived(errors['internet.mode']?.params?.id as WiredId | undefined);

  function probe(id: WiredId, again = false) {
    const p = byRole[id];
    if (!p) return;
    const known = probeCache.get(p.device);
    if (known && known.state !== 'failed' && !again) {
      probes[id] = known;
      return;
    }
    probes[id] = { state: 'checking' };
    void backend.wan.detect(p.device).then((r) => {
      const res: Probe = r.ok ? { state: 'done', result: r.data } : { state: 'failed' };
      probeCache.set(p.device, res);
      if (byRole[id]?.device === p.device) probes[id] = res;
    });
  }

  onMount(() => {
    void Promise.all([backend.wizard.defaults(), backend.ports.list(), backend.wan.status()]).then(
      ([dr, pr, wr]) => {
        base = dr.ok ? dr.data : null;
        for (const u of base?.internet?.uplinks ?? []) saved[u.interface] = u.orange?.username;
        ports = pr.ok ? pr.data : [];
        modems = wr.ok ? wr.data.modems : [];
        live = wr.ok ? wr.data.uplinks : [];
        const fromPorts = (wizard.sections.ports as WizardPlan['ports'])?.roles;
        roles = rolesForMode(
          fromPorts ?? base?.ports?.roles ?? Object.fromEntries(ports.map((p) => [p.device, p.role])),
          false,
        );
        suggested = suggestMode(roles);
        // The draft is a reactive proxy, which structuredClone refuses: work on a plain copy.
        const start =
          (draft ? ($state.snapshot(draft) as WizardInternet) : undefined) ??
          (base?.internet && base.internet.mode === suggested ? base.internet : undefined);
        for (const id of WIRED) {
          const had = start?.uplinks.find((u) => u.interface === id) ??
            base?.internet?.uplinks.find((u) => u.interface === id) ?? { interface: id, proto: 'dhcp' };
          const name =
            had.name ?? live.find((u) => u.interface === id)?.name ?? uplinkPorts(roles, ports)[id]?.name;
          store[id] = structuredClone({ ...had, ...(name ? { name } : {}) });
        }
        dual = start?.dual
          ? defaultDual(structuredClone(start.dual))
          : base?.internet?.dual
            ? defaultDual(structuredClone(base.internet.dual))
            : undefined;
        wwan = start?.wwan
          ? structuredClone(start.wwan)
          : base?.internet?.wwan
            ? structuredClone(base.internet.wwan)
            : undefined;
        bridged = !!wwan?.bridge;
        if (start?.satellite) sat = structuredClone(start.satellite); // mesh (#250)
        side = !!(start ?? base?.internet)?.ap?.side;
        choice = start?.mode ?? suggested;
        loaded = true;
        for (const id of WIRED) probe(id);
      },
    );
    registerNext(next);
    return () => registerNext(null);
  });

  // untrack: saving the draft reads all of it (JSON), which must not make these effects depend on it.
  $effect(() => {
    const v = loaded ? $state.snapshot(section) : undefined;
    if (v) untrack(() => onChange(v as WizardInternet));
  });
  $effect(() => {
    const ok = valid;
    untrack(() => onValid(ok));
  });
  // The frame's heading, "Next: …" and Back follow the page.
  $effect(() => {
    const v =
      page === 2
        ? {
            title: t('setup.internet.dual.title'),
            lead: t('setup.internet.dual.lead'),
            back: () => (page = 1),
          }
        : loaded && choice === 'dual'
          ? { next: t('setup.internet.dual.next') }
          : null;
    untrack(() => setView(v));
  });

  function choose(c: InternetChoice) {
    choice = c;
    server = {};
  }

  /** switch mode (#401): its roles are on the Port roles step, and it has no Internet step. */
  function useAsSwitch() {
    loaded = false; // this step's answers must not replace the section below
    setSection('internet', { mode: 'switch', uplinks: [] });
    goTo('ports');
  }

  function onChoiceKey(e: KeyboardEvent) {
    const by = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
    if (!by) return;
    e.preventDefault();
    const i = CHOICES.findIndex((c) => c.id === choice);
    const n = CHOICES[(i + by + CHOICES.length) % CHOICES.length]!.id;
    choose(n);
    void tick().then(() => document.getElementById(`${uid}-mode-${n}`)?.focus());
  }

  function setUplink(id: WiredId, u: WizardUplink) {
    store[id] = u;
    const i = needs(mode).indexOf(id);
    const prefix = `internet.uplinks.${i}.`;
    server = Object.fromEntries(Object.entries(server).filter(([k]) => !k.startsWith(prefix)));
  }

  function setDual(d: WizardDual) {
    dual = d;
    server = Object.fromEntries(Object.entries(server).filter(([k]) => !k.startsWith('internet.dual')));
  }

  function setWwan(w: WizardWwan) {
    wwan = w;
    server = Object.fromEntries(Object.entries(server).filter(([k]) => !k.startsWith('internet.wwan')));
  }

  const fieldId = (field: string) => `${uid}-${field.replaceAll('.', '-')}`;
  function err(field: string): string | undefined {
    if (server[field]) return issueMessage(field, server[field]);
    if (!errors[field] || !(showErrors || touched[fieldId(field)])) return undefined;
    return issueMessage(field, errors[field]);
  }
  function onfocusout(e: FocusEvent) {
    const id = (e.target as HTMLElement | null)?.id;
    if (id) touched[id] = true;
  }

  async function next(): Promise<boolean> {
    if (!loaded) return false;
    showErrors = true;
    if (Object.keys(errors).length) return focusFirst(Object.keys(errors));
    const ports = wizard.sections.ports as WizardPlan['ports'];
    const found = await internetIssues(base, {
      internet: $state.snapshot(section) as WizardInternet,
      ...(ports ? { ports: { roles: $state.snapshot(roles) } } : {}),
    });
    // First page of two connections: the details page has its own checks, so only this page's issues stop.
    const here =
      found && page === 1 ? Object.fromEntries(Object.entries(found).filter(([f]) => !onPage2(f))) : found;
    if (here && Object.keys(here).length) {
      server = here;
      return focusFirst(Object.keys(here));
    }
    if (mode === 'dual' && page === 1) {
      page = 2;
      showErrors = false;
      touched = {};
      return false;
    }
    return true;
  }

  async function focusFirst(fields: string[]): Promise<false> {
    await tick();
    for (const f of fields) {
      const el =
        document.getElementById(fieldId(f)) ??
        document.getElementById(fieldId(f.replace(/\.[a-z_]+$/, '.proto'))) ??
        document.getElementById(fieldId(f.replace(/\.\d+$/, ''))) ??
        (f.startsWith('internet.mode') || f === 'internet.uplinks'
          ? document.getElementById(`${uid}-mode-${choice}`)
          : null);
      if (el) {
        el.focus();
        break;
      }
    }
    return false;
  }

  const unplaced = $derived.by(() => {
    void page; // the fields on the page shown
    return Object.entries(server)
      .filter(([f]) => !document.getElementById(fieldId(f)) && f !== 'internet.mode')
      .map(([f, i]) => issueMessage(f, i));
  });
  const nameOf = (id: WiredId) => store[id].name ?? t(`setup.internet.defaultName.${id}`);
</script>

{#if !loaded}
  <Skeleton lines={5} announce />
{:else if page === 2}
  <div class="step" {onfocusout}>
    <div class="badges">
      <Badge tone="info" dot={false}>{t('setup.internet.dual.page')}</Badge>
      <Badge tone={mwan3Missing ? 'neutral' : 'success'}>
        {t(mwan3Missing ? 'setup.internet.dual.later' : 'setup.internet.dual.installed')}
      </Badge>
    </div>
    {#if unplaced.length}
      <Banner tone="danger" title={t('setup.internet.error.title')}>
        <ul class="list">
          {#each unplaced as m (m)}<li>{m}</li>{/each}
        </ul>
      </Banner>
    {/if}
    <DualDetails
      dual={dual ?? defaultDual()}
      {wwan}
      names={{ wan: nameOf('wan'), wan2: nameOf('wan2') }}
      ports={byRole}
      {live}
      {err}
      {fieldId}
      onChange={setDual}
      onWwan={setWwan}
    />
    <details class="adv">
      <summary>{t('setup.internet.advanced')}</summary>
      <pre>{preview(section, byRole)}</pre>
    </details>
  </div>
{:else}
  <div class="step" {onfocusout}>
    <div class="modes" role="radiogroup" aria-label={t('setup.internet.modes')} tabindex="-1">
      {#each CHOICES as c (c.id)}
        <button
          type="button"
          role="radio"
          class="choice"
          id="{uid}-mode-{c.id}"
          aria-checked={choice === c.id}
          tabindex={choice === c.id ? 0 : -1}
          onclick={() => choose(c.id)}
          onkeydown={onChoiceKey}
          aria-labelledby="{uid}-mode-{c.id}-t"
          aria-describedby="{uid}-mode-{c.id}-d"
        >
          <span class="top" aria-hidden="true">
            <span class="ico"><Icon name={c.icon} size={22} /></span>
            {#if c.id === suggested}<Badge tone="info">{t('setup.internet.suggested')}</Badge>{/if}
          </span>
          <span class="title">
            <span id="{uid}-mode-{c.id}-t">{t(`setup.internet.mode.${c.id}`)}</span>
            {#if c.id === suggested}<span class="m-badge" aria-hidden="true">
                <Badge tone="info">{t('setup.internet.suggested')}</Badge>
              </span>{/if}
          </span>
          <span class="sub" id="{uid}-mode-{c.id}-d">
            {#if c.id === suggested}<span class="sr-only">{t('setup.internet.suggested')}.</span>{/if}
            {t(`setup.internet.mode.${c.id}.text`)}
          </span>
        </button>
      {/each}
    </div>

    <p class="line">
      <Icon name="lan" size={16} />
      <span>
        {t('setup.internet.switch.what')}
        <Button variant="ghost" size="sm" onclick={useAsSwitch}>{t('setup.internet.switch.go')}</Button>
      </span>
    </p>

    {#if missing}
      <Banner tone="warning" title={t(`setup.internet.missing.${missing}.title`)}>
        {t(`setup.internet.missing.${missing}.body`)}
        {#snippet actions()}
          <Button onclick={() => goTo('ports')}>{t('setup.internet.missing.go')}</Button>
        {/snippet}
      </Banner>
    {/if}

    {#if unplaced.length}
      <Banner tone="danger" title={t('setup.internet.error.title')}>
        <ul class="list">
          {#each unplaced as m (m)}<li>{m}</li>{/each}
        </ul>
      </Banner>
    {/if}

    {#if needs(mode).length}
      <section class="panel uplinks" aria-label={t('setup.internet.uplinks')}>
        {#each needs(mode) as id, i (id)}
          <div class="sep">
            <Uplink
              uplink={store[id]}
              saved={saved[id]}
              index={i}
              port={byRole[id]}
              {modems}
              probe={probes[id]}
              {err}
              {fieldId}
              onChange={(u) => setUplink(id, u)}
              onProbe={() => probe(id, true)}
            />
          </div>
        {/each}
      </section>
    {/if}

    {#if tvFrom}
      <!-- TV box port (#425): the ports come before this step -->
      {const tvPorts = $derived(ports.filter((p) => roles[p.device] === 'tv').map((p) => p.label))}
      <p class="line">
        <Icon name="tv" size={16} />
        <span>
          {tvPorts.length ? t('tv.setup.port', { list: tvPorts.join(', ') }) : t(`tv.${tvFrom}.setup`)}
          <Button variant="ghost" size="sm" onclick={() => goTo('ports')}>{t('tv.setup.go')}</Button>
        </span>
      </p>
    {/if}

    {#if mode === 'wwan'}
      <WwanPicker value={wwan} {err} {fieldId} onChange={setWwan} />
      <ModeChoice
        value={bridged ? 'bridge' : 'repeater'}
        ssid={wwan?.ssid}
        onChange={(m) => {
          bridged = m === 'bridge';
          server = Object.fromEntries(Object.entries(server).filter(([k]) => k !== 'internet.wwan.bridge'));
        }}
      />
      {#if err('internet.wwan.bridge')}
        <span class="bridge-error" role="alert">{err('internet.wwan.bridge')}</span>
      {/if}
    {/if}

    {#if mode === 'satellite'}
      <!-- mesh (#250) -->
      <SatelliteForm
        value={sat}
        id={fieldId('internet.satellite.code')}
        error={err('internet.satellite.code')}
        backhaulError={err('internet.satellite.backhaul') ??
          err('internet.satellite.radio') ??
          err('internet.satellite.vxlan')}
        onChange={(v) => {
          sat = v;
          server = Object.fromEntries(
            Object.entries(server).filter(([k]) => !k.startsWith('internet.satellite')),
          );
        }}
      />
    {/if}

    {#if mode === 'ap'}
      <!-- access point mode (#345) -->
      <p class="line"><Icon name="info" size={16} /><span>{t('setup.internet.ap.what')}</span></p>
      <div class="panel">
        <Toggle
          label={t('setup.internet.ap.side')}
          description={t('setup.internet.ap.sideText')}
          bind:checked={side}
        />
      </div>
    {/if}

    {#if mode === 'dual'}
      {const d = $derived(dual ?? defaultDual())}
      {const first = $derived(
        (d.members.find((m) => m.metric === Math.min(...d.members.map((x) => x.metric)))?.interface ??
          'wan') as WiredId,
      )}
      <p class="line">
        <Icon name="info" size={16} />
        <span>
          {d.policy === 'balance'
            ? t('setup.internet.dual.balance', { a: nameOf('wan'), b: nameOf('wan2') })
            : t('setup.internet.dual.failover', {
                first: nameOf(first),
                second: nameOf(first === 'wan' ? 'wan2' : 'wan'),
              })}
        </span>
      </p>
    {/if}

    <details class="adv">
      <summary>{t('setup.internet.advanced')}</summary>
      <pre>{preview(section, byRole)}</pre>
    </details>
  </div>
{/if}

<style>
  .bridge-error {
    color: var(--danger);
    font-size: 12px;
  }
  .badges {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .step {
    display: flex;
    flex-direction: column;
    gap: 20px;
    min-width: 0;
  }
  .modes {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 12px;
    outline: none;
  }
  .choice {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 10px;
    min-width: 0;
    text-align: left;
    font: inherit;
    color: var(--ink);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    padding: 16px;
    cursor: pointer;
  }
  .choice:hover {
    border-color: var(--border-strong);
  }
  .choice:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .choice[aria-checked='true'] {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    padding: 15px;
  }
  .top {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    width: 100%;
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
  .m-badge {
    display: none;
  }
  .title {
    font-weight: 700;
    font-size: 15px;
    line-height: 20px;
  }
  .sub {
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  .panel {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    padding: 4px 20px;
  }
  .sep + .sep {
    border-top: 1px solid var(--border);
  }
  .line {
    display: flex;
    align-items: center;
    gap: 10px;
    margin: 0;
    font-size: 13px;
    line-height: 18px;
    color: var(--ink-muted);
  }
  .list {
    margin: 4px 0 0;
    padding-left: 18px;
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
  @media (max-width: 639.98px) {
    .modes {
      grid-template-columns: minmax(0, 1fr);
      gap: 8px;
    }
    .choice {
      display: grid;
      grid-template-columns: auto minmax(0, 1fr);
      column-gap: 12px;
      row-gap: 2px;
      padding: 12px;
    }
    .choice[aria-checked='true'] {
      padding: 11px;
    }
    .top {
      grid-row: span 2;
      width: auto;
    }
    .top :global(.badge) {
      display: none;
    }
    .m-badge {
      display: inline-flex;
      margin-left: 6px;
      vertical-align: middle;
    }
    .panel {
      padding: 0 16px;
    }
  }
</style>
