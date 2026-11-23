<!--
  Step 1, welcome (#22, board W1): what Orbo found (model, firmware, ports with link, radios), what the
  wizard does, what this router will be (main router or mesh node: must be known before Port roles), and
  "Restore from backup": an Orbo or LuCI `.tar.gz` goes to `wizard.restore` (staged as one change set), then
  through safe apply (countdown, Keep / Revert). After Keep the router is set up and the wizard ends.
-->
<script lang="ts">
  import { onMount, untrack } from 'svelte';
  import {
    backend,
    type ApiError,
    type BoardInfo,
    type PortInfo,
    type WifiBand,
    type WizardStatus,
  } from '$api';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import { apply } from '$lib/apply/apply.svelte';
  import ApplyBanner from '$lib/apply/ApplyBanner.svelte';
  import { outcomeText } from '$lib/apply/format';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import PortPanel, { type Port } from '$lib/components/PortPanel.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import { navigate } from '$lib/router.svelte';
  import { resetDraft } from '../draft.svelte';
  import type { StepProps, WizardMode } from '../steps';
  import { MAX_BYTES, checkArchive, toBase64, type ArchiveError } from '../welcome/restore';

  let { mode, setMode, onValid }: StepProps = $props();

  let board = $state.raw<BoardInfo | null>(null);
  let ram = $state<number | null>(null);
  let ports = $state.raw<PortInfo[] | null>(null);
  let status = $state.raw<WizardStatus | null>(null);
  let loading = $state(true);

  type Phase = 'idle' | 'uploading' | 'applying' | 'done';
  let phase: Phase = $state('idle');
  let fileError = $state<{ code: ArchiveError; name: string; size: number } | null>(null);
  let restoreError = $state.raw<{ title: string; body: string } | null>(null);
  let restored = $state.raw<{ configs: string[]; skipped: string[] } | null>(null);
  let outcome = $state.raw<{ title: string; body: string } | null>(null);
  let watching = $state(false);
  let dragging = $state(false);
  let input: HTMLInputElement | undefined = $state();

  onMount(() => {
    void load();
  });

  $effect(() => {
    const ok = phase === 'idle';
    untrack(() => onValid(ok));
  });

  // The countdown ended: Keep → the router is set up; revert or rollback → back to the welcome.
  $effect(() => {
    if (!watching || apply.active || apply.busy) return;
    untrack(() => void ended());
  });

  async function load() {
    const [b, i, p, s] = await Promise.all([
      backend.system.board(),
      backend.system.info(),
      backend.ports.list(),
      backend.wizard.status(),
    ]);
    board = b.ok ? b.data : null;
    ram = i.ok ? i.data.memory.total : null;
    ports = p.ok ? [...p.data].sort((a, c) => a.index - c.index) : null;
    status = s.ok ? s.data : null;
    loading = false;
  }

  const choices: { mode: WizardMode; icon: IconName; title: string; text: string }[] = [
    { mode: 'router', icon: 'internet', title: t('setup.mode.router'), text: t('setup.mode.router.text') },
    { mode: 'meshNode', icon: 'mesh', title: t('setup.mode.meshNode'), text: t('setup.mode.meshNode.text') },
  ];
  const promises: { icon: IconName; title: string; text: string }[] = [
    { icon: 'refresh', title: t('setup.welcome.promise.time'), text: t('setup.welcome.promise.timeText') },
    { icon: 'check', title: t('setup.welcome.promise.safe'), text: t('setup.welcome.promise.safeText') },
    { icon: 'external', title: t('setup.welcome.promise.luci'), text: t('setup.welcome.promise.luciText') },
  ];
  const BAND: Record<WifiBand, { name: string; note: string }> = {
    '2g': { name: '2.4 GHz', note: t('setup.welcome.radio.2g') },
    '5g': { name: '5 GHz', note: t('setup.welcome.radio.5g') },
    '6g': { name: '6 GHz', note: t('setup.welcome.radio.6g') },
  };

  const speed = (mbit?: number) => (mbit ? (mbit >= 1000 ? `${mbit / 1000} Gbps` : `${mbit} Mbps`) : '');
  const panel = $derived<Port[]>(
    (ports ?? []).map((p) => ({
      label: p.label,
      role: p.role,
      link: p.carrier ? 'up' : 'down',
      ...(p.speed ? { speed: speed(p.speed) } : {}),
      here: p.is_request_port,
    })),
  );
  const linked = $derived((ports ?? []).filter((p) => p.carrier).length);
  const radios = $derived(status?.radios ?? []);
  const facts = $derived(
    board
      ? [
          board.release.distribution + ' ' + board.release.version,
          board.release.target,
          ram ? t('setup.welcome.ram', { size: formatSize(ram) }) : '',
          board.hostname,
        ]
          .filter(Boolean)
          .join(' · ')
      : '',
  );

  /* ── restore from backup ─────────────────────────────────────────── */

  async function pick(file: File | undefined) {
    if (!file || phase !== 'idle') return;
    fileError = null;
    restoreError = null;
    outcome = null;
    const bytes = new Uint8Array(await file.arrayBuffer());
    const code = checkArchive(bytes);
    if (code) {
      fileError = { code, name: file.name, size: file.size };
      return;
    }
    phase = 'uploading';
    const r = await backend.wizard.restore(toBase64(bytes));
    if (!r.ok) {
      phase = 'idle';
      restoreError = errorOf(r.error);
      return;
    }
    restored = { configs: r.data.configs, skipped: r.data.skipped };
    await apply.refresh();
    phase = 'applying';
    await apply.apply();
    if (!apply.active) {
      const e = apply.error?.error;
      restoreError = e ? errorOf(e) : { title: t('apply.error.apply'), body: '' };
      await discardStaged();
      phase = 'idle';
      return;
    }
    watching = true;
  }

  function errorOf(e: ApiError): { title: string; body: string } {
    if (e.kind === 'conflict') return { title: t('apply.error.apply'), body: t('apply.conflict.apply') };
    if (e.kind === 'invalid') {
      const code = e.fields?.archive;
      return {
        title: t('setup.welcome.restore.failed'),
        body: t(code === 'too-long' ? 'setup.welcome.restore.too-big' : 'setup.welcome.restore.not-gzip', {
          max: formatSize(MAX_BYTES),
        }),
      };
    }
    const d = describeError(e);
    return { title: t('setup.welcome.restore.failed'), body: `${d.reason} ${d.fix}` };
  }

  async function ended() {
    watching = false;
    const last = apply.status?.last;
    if (apply.state === 'idle' && last?.outcome === 'kept') {
      phase = 'done';
      return;
    }
    outcome = last ? outcomeText(last, apply.appliedTimeout) : null;
    await discardStaged();
    restored = null;
    phase = 'idle';
  }

  async function discardStaged() {
    apply.dismiss();
    if (apply.state === 'staged') {
      await backend.apply.discard();
      await apply.refresh();
    }
  }

  function onDrop(e: DragEvent) {
    e.preventDefault();
    dragging = false;
    void pick(e.dataTransfer?.files[0]);
  }

  function toDashboard() {
    resetDraft();
    navigate('/');
  }
</script>

{#if phase === 'uploading'}
  <Skeleton lines={4} announce />
{:else if phase === 'applying'}
  <div class="stack">
    <ApplyBanner
      phase={apply.busy === 'apply' || (apply.state !== 'confirming' && apply.state !== 'rolling-back')
        ? 'applying'
        : apply.state}
      secondsLeft={apply.secondsLeft}
      total={apply.timeout}
      checks={apply.status?.checks ?? []}
      foreign={apply.foreign}
      busy={apply.busy === 'keep' || apply.busy === 'revert' ? apply.busy : null}
      onKeep={apply.keep}
      onRevert={apply.revert}
    />
    {#if restored}
      <p class="note">
        {t('setup.welcome.restore.configs', { list: restored.configs.join(', ') })}
        {#if restored.skipped.length}
          {t('setup.welcome.restore.skipped', { list: restored.skipped.join(', ') })}
        {/if}
      </p>
    {/if}
  </div>
{:else if phase === 'done'}
  <Banner tone="success" title={t('setup.welcome.restore.done')}>
    {t('setup.welcome.restore.doneBody')}
    {#snippet actions()}
      <Button variant="primary" iconEnd="chevron-right" onclick={toDashboard}>
        {t('setup.welcome.restore.dashboard')}
      </Button>
    {/snippet}
  </Banner>
{:else}
  <div class="stack">
    {#if outcome}
      <Banner tone="warning" title={outcome.title}>
        {outcome.body}
        {t('setup.welcome.restore.reverted')}
      </Banner>
    {/if}

    <div class="grid">
      <section class="panel device" aria-label={t('setup.welcome.device')}>
        {#if loading}
          <Skeleton lines={5} />
        {:else}
          <div class="head">
            <span class="ico found"><Icon name="check" size={22} /></span>
            <div class="who">
              <strong class="model">{board?.model ?? t('setup.welcome.unknownModel')}</strong>
              {#if facts}<span class="muted small">{facts}</span>{/if}
            </div>
            <span class="badge"><Badge tone="success" dot>{t('setup.welcome.detected')}</Badge></span>
          </div>

          {#if ports?.length}
            <div class="group">
              <div class="row">
                <strong>{t('setup.welcome.ports', { n: ports.length })}</strong>
                <span class="muted small">{t('setup.welcome.portsLinked', { n: linked })}</span>
              </div>
              <PortPanel size="sm" ports={panel} label={t('setup.welcome.portsLabel')} />
              <ul class="ports">
                {#each ports as p (p.device)}
                  <li>
                    <strong class="pl">{t('setup.welcome.port', { label: p.label })}</strong>
                    <span class="peer">
                      {[p.name, speed(p.speed), p.is_request_port ? t('setup.welcome.you') : '']
                        .filter(Boolean)
                        .join(' · ') || t('setup.welcome.nothing')}
                    </span>
                    <Badge tone={p.carrier ? 'success' : 'neutral'} dot>
                      {t(p.carrier ? 'setup.welcome.linkUp' : 'setup.welcome.noLink')}
                    </Badge>
                  </li>
                {/each}
              </ul>
            </div>
          {/if}

          <div class="group">
            <div class="row">
              <strong>{t('setup.welcome.radios', { n: radios.length })}</strong>
              {#if radios.some((r) => r.band === '6g')}<span class="muted small">Wi-Fi 6E</span>{/if}
            </div>
            {#if radios.length}
              <ul class="radios">
                {#each radios as r (r.radio)}
                  <li>
                    <Icon name="wifi" size={18} />
                    <span class="rt">
                      <strong>{BAND[r.band].name}</strong>
                      <span class="muted xsmall">{BAND[r.band].note}</span>
                    </span>
                  </li>
                {/each}
              </ul>
            {:else}
              <span class="muted small">{t('setup.welcome.noRadios')}</span>
            {/if}
          </div>
        {/if}
      </section>

      <div class="side">
        <section class="panel" aria-labelledby="welcome-does">
          <h2 id="welcome-does" class="text-heading">{t('setup.welcome.does')}</h2>
          {#each promises as pr (pr.title)}
            <div class="promise">
              <span class="pi"><Icon name={pr.icon} size={18} /></span>
              <span class="rt">
                <strong>{pr.title}</strong>
                <span class="muted small">{pr.text}</span>
              </span>
            </div>
          {/each}
        </section>

        <section class="panel" aria-labelledby="welcome-restore">
          <h2 id="welcome-restore" class="text-heading">{t('setup.welcome.restore.title')}</h2>
          <p class="muted">{t('setup.welcome.restore.text')}</p>
          <div
            class={['drop', dragging && 'over']}
            role="group"
            aria-label={t('setup.welcome.restore.title')}
            ondragover={(e) => {
              e.preventDefault();
              dragging = true;
            }}
            ondragleave={() => (dragging = false)}
            ondrop={onDrop}
          >
            <Button icon="backup" onclick={() => input?.click()}>{t('setup.welcome.restore.button')}</Button>
            <span class="muted xsmall">
              {t('setup.welcome.restore.drop')}
              {t('setup.welcome.restore.limit', { max: formatSize(MAX_BYTES) })}
            </span>
            <input
              bind:this={input}
              type="file"
              class="sr-only"
              tabindex="-1"
              aria-label={t('setup.welcome.restore.file')}
              accept=".tar.gz,.tgz,application/gzip,application/x-gzip"
              onchange={(e) => {
                void pick(e.currentTarget.files?.[0]);
                e.currentTarget.value = '';
              }}
            />
          </div>
          {#if fileError}
            <Banner tone="danger" title={t('setup.welcome.restore.cannot', { name: fileError.name })}>
              {t(`setup.welcome.restore.${fileError.code}`, {
                size: formatSize(fileError.size),
                max: formatSize(MAX_BYTES),
              })}
            </Banner>
          {/if}
          {#if restoreError}
            <Banner tone="danger" title={restoreError.title}>{restoreError.body}</Banner>
          {/if}
        </section>

        {#if status?.configured}
          <Banner tone="info" title={t('setup.welcome.configured.title')}>
            {t('setup.welcome.configured.body')}
          </Banner>
        {/if}
      </div>
    </div>

    <fieldset class="choices">
      <legend class="text-heading">{t('setup.mode.label')}</legend>
      {#each choices as c (c.mode)}
        <label class={['choice', mode === c.mode && 'on']}>
          <input
            type="radio"
            name="setup-mode"
            class="sr-only"
            value={c.mode}
            checked={mode === c.mode}
            onchange={() => setMode(c.mode)}
          />
          <span class="ico"><Icon name={c.icon} size={22} /></span>
          <span class="rt">
            <span class="title">{c.title}</span>
            <span class="sub">{c.text}</span>
          </span>
        </label>
      {/each}
    </fieldset>
  </div>
{/if}

<style>
  .stack {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .grid {
    display: grid;
    grid-template-columns: minmax(0, 7fr) minmax(0, 5fr);
    gap: 16px;
    align-items: start;
  }
  .side {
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
    display: flex;
    flex-direction: column;
    gap: 12px;
    min-width: 0;
    color: var(--ink);
  }
  .device {
    gap: 16px;
  }
  h2,
  p {
    margin: 0;
  }
  p {
    font-size: 14px;
  }
  .head {
    display: flex;
    align-items: center;
    gap: 14px;
  }
  .who {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .model {
    font-size: 17px;
    line-height: 22px;
  }
  .badge {
    margin-left: auto;
  }
  .ico {
    width: 44px;
    height: 44px;
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
  }
  .ico.found {
    background: var(--accent-tint);
    color: var(--accent-ink, var(--accent));
  }
  .group {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .row {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
    gap: 8px;
    font-size: 14px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .xsmall {
    font-size: 12px;
    line-height: 16px;
  }
  .note {
    color: var(--ink-muted);
  }
  .ports {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 0 20px;
    font-size: 13px;
  }
  .ports li {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 7px 0;
    border-bottom: 1px solid var(--border);
    min-width: 0;
  }
  .pl {
    width: 52px;
    flex-shrink: 0;
  }
  .peer {
    flex: 1;
    min-width: 0;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .radios {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 8px;
  }
  .radios li {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 14px;
  }
  .rt {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .promise {
    display: flex;
    gap: 12px;
    align-items: flex-start;
    font-size: 14px;
  }
  .pi {
    color: var(--accent);
    margin-top: 1px;
    display: inline-flex;
  }
  .drop {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 14px;
    border: 1px dashed var(--border-strong);
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
  }
  .drop.over {
    border-color: var(--accent);
    background: var(--accent-tint);
  }
  .choices {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
    margin: 0;
    padding: 0;
    border: 0;
    min-width: 0;
  }
  legend {
    padding: 0;
    margin-bottom: 10px;
  }
  .choice {
    display: flex;
    align-items: center;
    gap: 14px;
    min-width: 0;
    padding: 16px;
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    color: var(--ink);
    cursor: pointer;
  }
  .choice:hover {
    border-color: var(--border-strong);
  }
  .choice:has(:focus-visible) {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .choice.on {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    padding: 15px;
  }
  .on .ico {
    background: var(--accent);
    color: var(--on-accent);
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
  @media (max-width: 1099.98px) {
    .grid {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  @media (max-width: 639.98px) {
    .choices,
    .ports {
      grid-template-columns: minmax(0, 1fr);
    }
    .radios {
      grid-template-columns: minmax(0, 1fr);
    }
    .drop {
      flex-direction: column;
      align-items: stretch;
      text-align: center;
    }
    .stack :global(.btn) {
      min-height: 44px;
    }
  }
</style>
