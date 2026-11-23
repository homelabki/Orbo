<!--
  Join a mesh (#29, board W4c), shown in mesh node mode in the place of Port roles, Internet, LAN and Wi-Fi.
  1. On the main router, Mesh › Add a node shows a 6-digit code (valid 10 minutes).
  2. Pick the mesh (`mesh.scan`), type or paste the code, pick the backhaul, Pair (`mesh.join`). The pairing
     needs a wired path to the main router for its first exchange (#30), which the page says up front.
  The ticket (valid 10 minutes, counted down here) goes in the `mesh` section as a `WizardMesh`; the node's
  Wi-Fi then comes from the main router. Wrong code, lockout after 5 tries and expiry each say what to do.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { backend, type ApiError, type MeshJoin, type MeshNetwork, type WizardMesh } from '$api';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { describeError } from '$lib/states/describe';
  import type { StepProps } from '../steps';
  import {
    MAX_TRIES,
    TICKET_MS,
    digitsOf,
    formatCode,
    formatLeft,
    readJoin,
    saveJoin,
    type JoinInfo,
  } from '../mesh/plan';

  type Node = Extract<WizardMesh, { mode: 'node' }>;
  type Backhaul = Node['backhaul'];

  let { draft, onChange, onValid, setMode, goTo, registerNext }: StepProps<WizardMesh> = $props();

  const uid = $props.id();
  const BACKHAULS: { id: Backhaul; icon: IconName }[] = [
    { id: 'wireless', icon: 'wifi' },
    { id: 'wired', icon: 'lan' },
  ];

  const start = untrack(() => (draft?.mode === 'node' ? draft : undefined));
  let networks: MeshNetwork[] | undefined = $state();
  let scanFailed = $state(false);
  let scanning = $state(false);
  let meshId = $state(start?.mesh_id ?? '');
  let code = $state('');
  let backhaul = $state<Backhaul>(start?.backhaul ?? 'wireless');
  let pairing = $state(false);
  /** Wrong codes in a row; the main router cancels the code at the 5th. */
  let tries = $state(0);
  let problem = $state<
    | { kind: 'rejected' | 'locked' | 'expired' | 'gone' | 'timeout' | 'code' | 'ticket' }
    | { kind: 'other'; error: ApiError }
    | null
  >(null);
  let joined = $state<JoinInfo | null>(start ? readJoin(start.ticket) : null);
  let now = $state(Date.now());

  const net = $derived(networks?.find((n) => n.mesh_id === meshId));
  const left = $derived(joined ? Math.max(0, joined.deadline - now) : 0);
  const expired = $derived(!!joined && left <= 0);
  const valid = $derived(!!joined && !expired);
  const main = $derived(joined?.main ?? net?.main);

  async function scan() {
    scanning = true;
    scanFailed = false;
    const r = await backend.mesh.scan();
    scanning = false;
    if (!r.ok) {
      scanFailed = true;
      return;
    }
    networks = r.data;
    if (!r.data.some((n) => n.mesh_id === meshId) && !joined) meshId = r.data[0]?.mesh_id ?? '';
  }

  onMount(() => {
    void scan();
    const timer = setInterval(() => (now = Date.now()), 1000);
    registerNext(next);
    return () => {
      clearInterval(timer);
      registerNext(null);
    };
  });

  $effect(() => {
    const ok = valid;
    untrack(() => onValid(ok));
  });

  /** Anything that changes what would be paired forgets an earlier pairing. */
  function forget() {
    joined = null;
  }

  function pick(id: string) {
    if (id === meshId) return;
    meshId = id;
    problem = null;
    forget();
  }

  function setCode(raw: string) {
    code = digitsOf(raw);
    if (problem && problem.kind !== 'gone') problem = null;
    if (tries >= MAX_TRIES) tries = 0; // a new code from the main router
  }

  function onPaste(e: ClipboardEvent) {
    const text = e.clipboardData?.getData('text') ?? '';
    e.preventDefault();
    setCode(text);
    const el = e.currentTarget as HTMLInputElement;
    el.value = formatCode(code);
  }

  function setBackhaul(b: Backhaul) {
    backhaul = b;
    if (joined) {
      // The ticket does not depend on the backhaul: keep the pairing, change the plan.
      const v: Node = { mode: 'node', mesh_id: joined.mesh_id, ticket: joined.ticket, backhaul: b };
      onChange(v);
    }
  }
  function onBackhaulKey(e: KeyboardEvent) {
    if (!['ArrowRight', 'ArrowDown', 'ArrowLeft', 'ArrowUp'].includes(e.key)) return;
    e.preventDefault();
    const n = backhaul === 'wireless' ? 'wired' : 'wireless';
    setBackhaul(n);
    void tick().then(() => document.getElementById(`${uid}-bh-${n}`)?.focus());
  }

  const canPair = $derived(!pairing && !!net && code.length === 6 && tries < MAX_TRIES);

  async function pair() {
    if (!canPair) return;
    pairing = true;
    problem = null;
    const r = await backend.mesh.join(meshId, code, backhaul);
    pairing = false;
    if (r.ok) {
      tries = 0;
      setJoined(r.data);
      return;
    }
    const f = r.error.fields ?? {};
    if (f.code === 'rejected') {
      tries += 1;
      problem = { kind: tries >= MAX_TRIES ? 'locked' : 'rejected' };
    } else if (f.code === 'expired') problem = { kind: 'expired' };
    else if (f.code === 'bad-value') problem = { kind: 'code' };
    else if (f.mesh_id === 'not-found') problem = { kind: 'gone' };
    else if (r.error.kind === 'timeout') problem = { kind: 'timeout' };
    else problem = { kind: 'other', error: r.error };
    await tick();
    document.getElementById(`${uid}-code`)?.focus();
  }

  function setJoined(j: MeshJoin) {
    const info: JoinInfo = {
      mesh_id: j.mesh_id,
      ticket: j.ticket,
      main: j.main,
      networks: j.networks,
      deadline: Date.now() + TICKET_MS,
    };
    now = Date.now();
    joined = info;
    saveJoin(info);
    code = '';
    onChange({ mode: 'node', mesh_id: j.mesh_id, ticket: j.ticket, backhaul });
    void tick().then(() => document.getElementById(`${uid}-result`)?.focus());
  }

  /** Next: the router checks the node plan (`admin`, `system`, `mesh`); a refused ticket means pair again. */
  async function next(): Promise<boolean> {
    if (!joined || expired) return false;
    const d = await backend.wizard.defaults();
    if (!d.ok) return true; // stage checks it again at the review
    const r = await backend.wizard.validate({
      admin: d.data.admin,
      system: d.data.system,
      mesh: { mode: 'node', mesh_id: joined.mesh_id, ticket: joined.ticket, backhaul },
    });
    const issue = r.ok ? r.data.errors.find((i) => i.field.startsWith('mesh')) : undefined;
    if (!issue) return true;
    forget();
    problem = issue.field === 'mesh.mesh_id' ? { kind: 'gone' } : { kind: 'ticket' };
    await tick();
    document.getElementById(`${uid}-code`)?.focus();
    return false;
  }

  function again() {
    forget();
    void tick().then(() => document.getElementById(`${uid}-code`)?.focus());
  }

  function asRouter() {
    setMode('router');
    goTo('internet');
  }

  const errorText = $derived.by(() => {
    if (!problem) return undefined;
    if (problem.kind === 'rejected') return t('setup.mesh.error.rejected', { count: MAX_TRIES - tries });
    if (problem.kind === 'other') {
      const d = describeError(problem.error);
      return `${d.reason} ${d.fix}`;
    }
    return t(`setup.mesh.error.${problem.kind}`);
  });

  const previewText = $derived(
    [
      `/etc/config/wireless   config wifi-iface 'mesh0'  option mode 'mesh'  option mesh_id '${joined?.mesh_id ?? (meshId || '…')}'  option encryption 'sae'`,
      backhaul === 'wired'
        ? `/etc/config/network    config interface 'lan'  option proto 'dhcp'   (${t('setup.mesh.adv.wired')})`
        : `/etc/config/network    config interface 'lan'  option proto 'dhcp'   (${t('setup.mesh.adv.from', { host: main?.hostname ?? '…' })})`,
      `/etc/config/dhcp       config dhcp 'lan'  option ignore '1'`,
    ].join('\n'),
  );
</script>

<div class="step">
  <section class="panel one" aria-labelledby="{uid}-s1">
    <span class="num" aria-hidden="true">1</span>
    <div class="grow">
      <h2 id="{uid}-s1" class="text-heading">{t('setup.mesh.s1.title')}</h2>
      <span class="muted">{t('setup.mesh.s1.text')}</span>
    </div>
    {#if main}
      <span class="muted mono where">
        {main.address ? `${main.hostname} · ${main.address}` : main.hostname}
      </span>
    {/if}
  </section>

  <Banner tone="warning" icon="lan" title={t('setup.mesh.cable.title')}>
    {t('setup.mesh.cable.body')}
  </Banner>

  <section class="panel two" aria-labelledby="{uid}-s2">
    <div class="head">
      <span class="num" aria-hidden="true">2</span>
      <div class="grow">
        <h2 id="{uid}-s2" class="text-heading">{t('setup.mesh.s2.title')}</h2>
        <span class="muted">{t('setup.mesh.s2.text')}</span>
      </div>
      <Button variant="ghost" size="sm" icon="refresh" disabled={scanning} onclick={() => void scan()}>
        {t('setup.mesh.rescan')}
      </Button>
    </div>

    {#if scanFailed}
      <p class="error">{t('setup.mesh.scanFailed')}</p>
    {:else if !networks}
      <Skeleton lines={2} announce />
    {:else if !networks.length}
      <p class="muted">{t('setup.mesh.none')}</p>
    {:else}
      <div class="list" role="radiogroup" aria-label={t('setup.mesh.list')}>
        {#each networks as n (n.mesh_id)}
          {@const on = n.mesh_id === meshId}
          {@const tone = n.quality >= 60 ? 'success' : n.quality >= 35 ? 'warning' : 'danger'}
          <label class={['net', on && 'on']}>
            <input type="radio" name="{uid}-mesh" checked={on} onchange={() => pick(n.mesh_id)} />
            <span class="ico" aria-hidden="true"><Icon name="mesh" size={22} /></span>
            <span class="grow name">
              <strong>{n.name}</strong>
              <span class="muted small num-t">
                {t('setup.mesh.net.sub', {
                  host: n.main.hostname,
                  dbm: n.signal,
                  band: t(`setup.mesh.band.${n.band}`),
                })}
              </span>
            </span>
            <span class="sig">
              <span class="small">{t(`setup.mesh.signal.${tone}`)}</span>
              <Meter
                value={n.quality}
                {tone}
                label={t('setup.mesh.meter', {
                  name: n.name,
                  level: t(`setup.internet.wwan.signal.${tone}`),
                })}
              />
            </span>
          </label>
        {/each}
      </div>
    {/if}

    <div class="cols">
      {#if joined && !expired}
        <div class="result" id="{uid}-result" tabindex="-1" role="status">
          <span class="ok" aria-hidden="true"><Icon name="check" size={18} /></span>
          <div class="grow">
            <strong>{t('setup.mesh.paired', { host: joined.main.hostname })}</strong>
            <span class="muted small">
              {t('setup.mesh.copied', { networks: joined.networks.join(', ') })}
            </span>
            <span class="muted small num-t">{t('setup.mesh.left', { time: formatLeft(left) })}</span>
          </div>
          <Button variant="ghost" size="sm" onclick={again}>{t('setup.mesh.again')}</Button>
        </div>
      {:else}
        <div class="code">
          <TextField
            label={t('setup.mesh.code')}
            id="{uid}-code"
            mono
            inputmode="numeric"
            maxlength={7}
            autocomplete="one-time-code"
            placeholder="000 000"
            value={formatCode(code)}
            hint={t('setup.mesh.codeHint')}
            error={errorText}
            oninput={(e) => {
              setCode(e.currentTarget.value);
              e.currentTarget.value = formatCode(code);
            }}
            onpaste={onPaste}
            onkeydown={(e) => {
              if (e.key === 'Enter') {
                e.preventDefault();
                void pair();
              }
            }}
          />
          <Button variant="primary" disabled={!canPair} onclick={() => void pair()}>
            {pairing ? t('setup.mesh.pairing') : t('setup.mesh.pair')}
          </Button>
          {#if pairing}
            <span class="muted small" role="status">
              {t('setup.mesh.pairingWith', { host: net?.main.hostname ?? '' })}
            </span>
          {/if}
          {#if expired}
            <p class="error" role="alert">{t('setup.mesh.error.ticket')}</p>
          {/if}
        </div>
      {/if}

      <div class="bh">
        <span class="text-label" id="{uid}-bh">{t('setup.mesh.backhaul')}</span>
        <div class="bh-list" role="radiogroup" aria-labelledby="{uid}-bh">
          {#each BACKHAULS as b (b.id)}
            <button
              type="button"
              role="radio"
              class="choice"
              id="{uid}-bh-{b.id}"
              aria-checked={backhaul === b.id}
              tabindex={backhaul === b.id ? 0 : -1}
              aria-labelledby="{uid}-bh-{b.id}-t"
              aria-describedby="{uid}-bh-{b.id}-d"
              onclick={() => setBackhaul(b.id)}
              onkeydown={onBackhaulKey}
            >
              <span class="ico" aria-hidden="true"><Icon name={b.icon} size={22} /></span>
              <span class="txt">
                <span class="title" id="{uid}-bh-{b.id}-t">{t(`setup.mesh.backhaul.${b.id}`)}</span>
                <span class="sub" id="{uid}-bh-{b.id}-d">{t(`setup.mesh.backhaul.${b.id}.text`)}</span>
              </span>
            </button>
          {/each}
        </div>
      </div>
    </div>
  </section>

  <Banner tone="info" icon="wifi" title={t('setup.mesh.wifi.title')}>
    {joined
      ? t('setup.mesh.wifi.body', { networks: joined.networks.join(', ') })
      : t('setup.mesh.wifi.generic')}
  </Banner>

  <p class="switch">
    <Button variant="ghost" onclick={asRouter}>{t('setup.mesh.asRouter')}</Button>
  </p>

  <details class="adv">
    <summary>{t('setup.internet.advanced')}</summary>
    <pre>{previewText}</pre>
  </details>
</div>

<style>
  .step {
    display: flex;
    flex-direction: column;
    gap: 16px;
    min-width: 0;
  }
  .panel {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    padding: 20px;
    min-width: 0;
  }
  .one,
  .head {
    display: flex;
    align-items: center;
    gap: 14px;
  }
  .two {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .num {
    width: 28px;
    height: 28px;
    border-radius: 99px;
    background: var(--accent);
    color: var(--on-accent);
    display: flex;
    align-items: center;
    justify-content: center;
    font-weight: 700;
    font-size: 14px;
    flex-shrink: 0;
  }
  .grow {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  h2 {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  .small {
    font-size: 12px;
    line-height: 16px;
  }
  .mono {
    font-family: var(--font-mono, ui-monospace, monospace);
  }
  .num-t {
    font-variant-numeric: tabular-nums;
  }
  .where {
    flex-shrink: 0;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 12px;
    font-weight: 500;
  }
  .list {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .net {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 56px;
    box-sizing: border-box;
    padding: 10px 14px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    cursor: pointer;
  }
  .net.on {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    padding: 9px 13px;
  }
  .net:has(:focus-visible) {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .net input {
    margin: 0;
    accent-color: var(--accent);
  }
  .name strong {
    font-size: 14px;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    color: var(--ink);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .net.on .ico,
  .choice[aria-checked='true'] .ico {
    background: var(--accent);
    color: var(--on-accent);
  }
  .sig {
    width: 96px;
    flex-shrink: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
    text-align: right;
  }
  .cols {
    display: grid;
    grid-template-columns: minmax(0, 1fr) minmax(0, 1.4fr);
    gap: 16px;
    align-items: start;
  }
  .code {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 10px;
  }
  .code :global(.field) {
    width: 100%;
  }
  .code :global(input) {
    font-size: 20px;
    letter-spacing: 0.08em;
  }
  .result {
    display: flex;
    align-items: flex-start;
    gap: 12px;
    padding: 12px;
    border: 1px solid var(--success);
    border-radius: var(--radius-md);
    background: var(--surface);
    outline: none;
  }
  .result:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .ok {
    width: 28px;
    height: 28px;
    border-radius: 99px;
    background: var(--success);
    color: var(--on-accent);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .bh {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .bh-list {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 10px;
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
    padding: 14px;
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
    padding: 13px;
  }
  .txt {
    display: flex;
    flex-direction: column;
    gap: 3px;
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
  .switch {
    margin: 0;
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
    .cols {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  @media (max-width: 639.98px) {
    .panel {
      padding: 16px;
    }
    .one {
      flex-wrap: wrap;
    }
    .where {
      flex-basis: 100%;
      padding-left: 42px;
    }
    .bh-list {
      grid-template-columns: minmax(0, 1fr);
    }
    .choice {
      flex-direction: row;
      align-items: center;
    }
    .sig {
      width: 64px;
    }
    .code :global(.btn) {
      width: 100%;
      min-height: 44px;
    }
  }
</style>
