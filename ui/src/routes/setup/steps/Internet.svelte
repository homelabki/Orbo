<!--
  Step 4, Internet (#26, board W4): how this router reaches the internet. One connection, two (dual WAN,
  suggested when Port roles gave two internet ports), an upstream Wi-Fi, or "Mesh node" (Next switches the
  wizard to mesh node mode, which skips this step). Per wired uplink: DHCP, PPPoE (+ VLAN ID), static IP, or
  4G when a modem is detected, with what answered when the router probed the port (`wan.detect`).
  Extension point: dual WAN details (#27, W4b) edit `dual` and `wwan.backup` from `defaultDual()`. In mesh node
  mode this step is replaced by Join a mesh (`Mesh.svelte`, #29, W4c). Checked by `wizard.validate` on Next.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import {
    backend,
    type ModemInfo,
    type PortInfo,
    type PortRoles,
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
  import { wizard } from '../draft.svelte';
  import type { StepProps } from '../steps';
  import {
    WIRED,
    cleanUplink,
    defaultDual,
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
  import Uplink from '../internet/Uplink.svelte';
  import WwanPicker from '../internet/WwanPicker.svelte';

  let { draft, onChange, onValid, setMode, goTo, registerNext }: StepProps<WizardInternet> = $props();

  const CHOICES: { id: InternetChoice; icon: IconName }[] = [
    { id: 'single', icon: 'internet' },
    { id: 'dual', icon: 'backup' },
    { id: 'wwan', icon: 'wifi' },
    { id: 'mesh', icon: 'mesh' },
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
  let roles: PortRoles = $state({});
  let ports: PortInfo[] = $state([]);
  let modems: ModemInfo[] = $state([]);
  let probes: Partial<Record<WiredId, Probe>> = $state({});
  let base: WizardPlan | null = null;
  let server: InternetErrors = $state({});
  let touched: Record<string, boolean> = $state({});
  let showErrors = $state(false);

  const mode = $derived<WizardInternet['mode']>(choice === 'mesh' ? suggested : choice);
  const byRole = $derived(uplinkPorts(roles, ports));
  const section = $derived.by((): WizardInternet => {
    const v: WizardInternet = { mode, uplinks: needs(mode).map((id) => cleanUplink(store[id])) };
    if (mode === 'dual') v.dual = dual ?? defaultDual();
    if (mode === 'wwan' && wwan) v.wwan = { ...wwan, backup: false };
    if (mode === 'dual' && wwan?.backup) v.wwan = wwan;
    return v;
  });
  const errors = $derived(loaded ? internetErrors(section, roles) : {});
  const valid = $derived(loaded && (choice === 'mesh' || Object.keys(errors).length === 0));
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
        ports = pr.ok ? pr.data : [];
        modems = wr.ok ? wr.data.modems : [];
        const fromPorts = (wizard.sections.ports as WizardPlan['ports'])?.roles;
        roles = fromPorts ?? base?.ports?.roles ?? Object.fromEntries(ports.map((p) => [p.device, p.role]));
        suggested = suggestMode(roles);
        // The draft is a reactive proxy, which structuredClone refuses: work on a plain copy.
        const start =
          (draft ? ($state.snapshot(draft) as WizardInternet) : undefined) ??
          (base?.internet && base.internet.mode === suggested ? base.internet : undefined);
        const live = wr.ok ? wr.data.uplinks : [];
        for (const id of WIRED) {
          const had = start?.uplinks.find((u) => u.interface === id) ??
            base?.internet?.uplinks.find((u) => u.interface === id) ?? { interface: id, proto: 'dhcp' };
          const name =
            had.name ?? live.find((u) => u.interface === id)?.name ?? uplinkPorts(roles, ports)[id]?.name;
          store[id] = structuredClone({ ...had, ...(name ? { name } : {}) });
        }
        dual = start?.dual
          ? structuredClone(start.dual)
          : base?.internet?.dual
            ? structuredClone(base.internet.dual)
            : undefined;
        wwan = start?.wwan ? structuredClone(start.wwan) : undefined;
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
    const v = loaded && choice !== 'mesh' ? $state.snapshot(section) : undefined;
    if (v) untrack(() => onChange(v as WizardInternet));
  });
  $effect(() => {
    const ok = valid;
    untrack(() => onValid(ok));
  });

  function choose(c: InternetChoice) {
    choice = c;
    server = {};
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
    if (choice === 'mesh') {
      // Mesh node mode hides this step: the frame moves on to the next step that is shown.
      setMode('meshNode');
      return false;
    }
    showErrors = true;
    if (Object.keys(errors).length) return focusFirst(Object.keys(errors));
    const ports = wizard.sections.ports as WizardPlan['ports'];
    const found = await internetIssues(base, {
      internet: $state.snapshot(section) as WizardInternet,
      ...(ports ? { ports } : {}),
    });
    if (!found || !Object.keys(found).length) return true;
    server = found;
    return focusFirst(Object.keys(found));
  }

  async function focusFirst(fields: string[]): Promise<false> {
    await tick();
    for (const f of fields) {
      const el =
        document.getElementById(fieldId(f)) ??
        document.getElementById(fieldId(f.replace(/\.[a-z_]+$/, '.proto'))) ??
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

  const unplaced = $derived(
    Object.entries(server)
      .filter(([f]) => !document.getElementById(fieldId(f)) && f !== 'internet.mode')
      .map(([f, i]) => issueMessage(f, i)),
  );
  const nameOf = (id: WiredId) => store[id].name ?? t(`setup.internet.defaultName.${id}`);
</script>

{#if !loaded}
  <Skeleton lines={5} announce />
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

    {#if choice === 'mesh'}
      <Banner tone="info" icon="mesh" title={t('setup.internet.mesh.title')}>
        {t('setup.internet.mesh.body')}
      </Banner>
    {:else}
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

      {#if mode === 'wwan'}
        <WwanPicker value={wwan} {err} {fieldId} onChange={setWwan} />
      {/if}

      {#if mode === 'dual'}
        {@const d = dual ?? defaultDual()}
        {@const first = (d.members.find((m) => m.metric === Math.min(...d.members.map((x) => x.metric)))
          ?.interface ?? 'wan') as WiredId}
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
    {/if}
  </div>
{/if}

<style>
  .step {
    display: flex;
    flex-direction: column;
    gap: 20px;
    min-width: 0;
  }
  .modes {
    display: grid;
    grid-template-columns: repeat(4, minmax(0, 1fr));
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
  @media (max-width: 1099.98px) {
    .modes {
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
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
