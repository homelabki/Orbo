<!--
  Step 8, review and apply (#34, boards W8 and W8b). Reads the whole draft, turns it into one `WizardPlan`
  (./review/plan.ts: sections not visited keep the router's defaults) and shows a card per step with Edit.
  `wizard.validate` decides: errors block "Apply settings", warnings show on their card, and the UCI changes
  are listed under "Show all changes". Apply: `wizard.stage` (one change set) → safe apply (countdown, health
  checks, Keep / Revert, the router rolls back on its own) → after Keep, `wizard.finish` writes the password
  and marks the router set up. When this page will be lost (new address or Wi-Fi), the reconnect guide says
  where to go. A revert or rollback brings the review back with the draft intact.
-->
<script lang="ts">
  import { onMount, untrack } from 'svelte';
  import {
    backend,
    type ApiError,
    type PortInfo,
    type WizardIssue,
    type WizardPlan,
    type WizardValidation,
  } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import ApplyBanner from '$lib/apply/ApplyBanner.svelte';
  import { outcomeText, rawLine } from '$lib/apply/format';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import PortPanel, { DENSE, type Port } from '$lib/components/PortPanel.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import { describeError } from '$lib/states/describe';
  import { setSection, wizard } from '../draft.svelte';
  import { panelPort } from '../ports/roles';
  import { discardStaged, toDashboard } from '../leave';
  import { finishSetup } from '../status';
  import { STEPS, type StepId, type StepProps } from '../steps';
  import {
    buildPlan,
    encryptionName,
    issueText,
    portsLine,
    stepFor,
    uplinkName,
    uplinkNote,
  } from '../review/plan';
  import Reconnect from '../review/Reconnect.svelte';
  import RouterPackages from '../review/RouterPackages.svelte'; // router packages (#403)
  import WantedPackages from '$lib/states/WantedPackages.svelte'; // router packages (#403)
  import { BRIDGE_TIMEOUT } from '$lib/bridge/bridge'; // bridge mode (#232)
  import { mainOfCode } from '$lib/mesh/mesh'; // mesh (#250)

  let { onValid, goTo, registerNext }: StepProps = $props();

  type Phase = 'loading' | 'failed' | 'review' | 'applying' | 'finishing' | 'done';
  let phase: Phase = $state('loading');
  let loadError = $state.raw<ApiError | null>(null);
  let base = $state.raw<WizardPlan | null>(null);
  let ports = $state.raw<PortInfo[]>([]);
  let validation = $state.raw<WizardValidation | null>(null);
  /** The plan that was staged, and its reconnect info: kept while applying, even if the review reloads. */
  let staged = $state.raw<{ plan: WizardPlan; reconnect: WizardValidation['reconnect'] } | null>(null);
  let actionError = $state.raw<{ title: string; body: string } | null>(null);
  let finishError = $state.raw<ApiError | null>(null);
  /** How the last try ended when it did not stick (reverted, rolled back). */
  let outcome = $state.raw<{
    tone: 'info' | 'warning' | 'danger' | 'success';
    title: string;
    body: string;
  } | null>(null);
  /** The apply call returned and the countdown runs: its end (Keep, revert, rollback) is watched below. */
  let watching = $state(false);
  let release: ((ok: boolean) => void) | null = null;

  /** Title and one-paragraph body for an error banner. */
  function errText(e: ApiError, title: string): { title: string; body: string } {
    const d = describeError(e);
    return { title, body: `${d.reason} ${d.fix}` };
  }

  const shownIds = STEPS.map((s) => s.id);
  const plan = $derived(base ? buildPlan($state.snapshot(wizard.sections), base) : null);
  const isSwitch = $derived(plan?.internet?.mode === 'switch'); // #401
  const errors = $derived(validation?.errors ?? []);
  const warnings = $derived(validation?.warnings ?? []);
  const changes = $derived(validation?.changes ?? []);
  const confirming = $derived(apply.state === 'confirming' && !apply.foreign);
  const reconnect = $derived(staged?.reconnect ?? validation?.reconnect);
  const homeKey = $derived((staged?.plan ?? plan)?.wifi?.networks.find((n) => n.network === 'lan')?.key);

  onMount(() => {
    void load();
    registerNext(applyPlan);
    return () => {
      registerNext(null);
      release?.(false);
    };
  });

  $effect(() => {
    const ok = phase === 'review' && !!validation?.valid;
    untrack(() => onValid(ok));
  });

  // The countdown ended: Keep → finish; revert, rollback or a failed check → back to the review.
  $effect(() => {
    if (!watching || apply.active || apply.busy) return;
    untrack(() => void ended());
  });

  async function load() {
    phase = 'loading';
    loadError = null;
    const [d, p] = await Promise.all([backend.wizard.defaults(), backend.ports.list()]);
    if (!d.ok) {
      loadError = d.error;
      phase = 'failed';
      return;
    }
    base = d.data;
    ports = p.ok ? p.data : [];
    await apply.refresh();
    // Back on this page while the wizard's change set waits for Keep (reload, or the new address).
    if (apply.active) {
      phase = 'applying';
      watching = true;
      return;
    }
    // Kept from somewhere else, but not finished yet: finish now.
    const s = await backend.wizard.status();
    if (s.ok && s.data.pending && apply.state === 'idle' && apply.status?.last?.outcome === 'kept') {
      const f = await finishSetup();
      if (f.ok) {
        phase = 'done';
        return;
      }
    }
    await validate();
  }

  async function validate() {
    if (!plan) return;
    const r = await backend.wizard.validate($state.snapshot(plan) as WizardPlan);
    if (!r.ok) {
      loadError = r.error;
      phase = 'failed';
      return;
    }
    validation = r.data;
    phase = 'review';
  }

  /** "Apply settings": stage the plan as one change set, then safe apply. Resolves when the countdown ends. */
  async function applyPlan(): Promise<boolean> {
    if (!plan || !validation?.valid || phase !== 'review') return false;
    actionError = null;
    outcome = null;
    const snapshot = $state.snapshot(plan) as WizardPlan;
    const r = await backend.wizard.stage(snapshot);
    if (!r.ok) {
      actionError =
        r.error.kind === 'conflict'
          ? { title: t('apply.error.apply'), body: t('apply.conflict.apply') }
          : errText(r.error, t('setup.review.stageFailed'));
      // The router found problems the last check did not: show them.
      if (r.error.kind === 'invalid') await validate();
      return false;
    }
    staged = { plan: snapshot, reconnect: validation.reconnect };
    // Nothing to change in UCI (the answers match the router): only the password and SSH are left to write.
    if (r.data.state !== 'staged' || r.data.changes === 0) {
      staged = null;
      await finish();
      return false;
    }
    phase = 'applying';
    await apply.refresh();
    // bridge mode (#232): the computer needs a new address before it can press Keep.
    await apply.apply(staged.reconnect?.bridge ? BRIDGE_TIMEOUT : undefined);
    if (!apply.active) {
      const e = apply.error?.error;
      actionError =
        e?.kind === 'conflict'
          ? { title: t('apply.error.apply'), body: t('apply.conflict.apply') }
          : e
            ? errText(e, t('apply.error.apply'))
            : { title: t('apply.error.apply'), body: '' };
      await discardStaged();
      staged = null;
      phase = 'review';
      return false;
    }
    watching = true;
    return new Promise<boolean>((res) => (release = res));
  }

  async function ended() {
    watching = false;
    const last = apply.status?.last;
    if (apply.state === 'idle' && last?.outcome === 'kept') {
      await finish();
    } else {
      outcome = last ? outcomeText(last, apply.appliedTimeout) : null;
      // The router stages the reverted changes again; the draft holds them, so start clean.
      await discardStaged();
      staged = null;
      await validate();
    }
    release?.(false);
    release = null;
  }

  async function finish() {
    phase = 'finishing';
    finishError = null;
    const r = await finishSetup();
    if (!r.ok) finishError = r.error;
    phase = 'done';
  }

  /* ── summary ─────────────────────────────────────────────────────── */

  const issuesOf = (list: WizardIssue[], step: StepId) =>
    list.filter((i) => stepFor(i.step, shownIds) === step);
  const cardSteps: StepId[] = ['admin', 'ports', 'internet', 'lan', 'wifi', 'system'];
  const looseWarnings = $derived(warnings.filter((w) => !cardSteps.includes(stepFor(w.step, shownIds))));

  const roles = $derived(plan?.ports?.roles ?? {});
  const panel = $derived<Port[]>(
    [...ports].sort((a, b) => a.index - b.index).map((p) => panelPort(p, roles[p.device] ?? p.role)),
  );

  const internetMeta = $derived.by(() => {
    const i = plan?.internet;
    if (!i) return undefined;
    if (i.mode === 'dual')
      return t(
        i.dual?.policy === 'balance' ? 'setup.review.internet.balance' : 'setup.review.internet.failover',
      );
    if (i.mode === 'satellite') return t('setup.review.internet.satellite'); // mesh (#250)
    if (i.mode === 'ap' || i.mode === 'switch') return t(`internet.mode.${i.mode}`); // #345, #401
    return t(i.mode === 'wwan' ? 'setup.review.internet.wwan' : 'setup.review.internet.single');
  });
  const priorityOf = (id: string) => {
    const members = [...(plan?.internet?.dual?.members ?? [])].sort((a, b) => a.metric - b.metric);
    const i = members.findIndex((m) => m.interface === id);
    return i < 0 ? undefined : i + 1;
  };
  const dnsText = $derived.by(() => {
    const d = plan?.lan?.dns;
    if (!d) return '';
    if (d.mode === 'custom') return t('setup.review.lan.dnsCustom', { list: d.servers.join(', ') });
    return t(d.mode === 'encrypted' ? 'setup.review.lan.dnsEncrypted' : 'setup.review.lan.dnsProvider');
  });
  const tail = (ip: string) => `.${ip.split('.').pop()}`;
  const stepLabel = (id: StepId) => t(`setup.step.${id}`);
  const NET_ROLE = { lan: 'lan', guest: 'guest', iot: 'iot' } as const;
  const NET_NAME = {
    lan: 'setup.review.wifi.home',
    guest: 'setup.review.wifi.guest',
    iot: 'setup.review.wifi.iot',
  };
  const BAND = { '2g': '2.4 GHz', '5g': '5 GHz', '6g': '6 GHz' } as const;
</script>

{#snippet edit(id: StepId)}
  <Button
    variant="ghost"
    size="sm"
    aria-label={t('setup.review.editStep', { step: stepLabel(id) })}
    onclick={() => goTo(id)}
  >
    {t('setup.review.edit')}
  </Button>
{/snippet}

{#snippet issueList(list: WizardIssue[], tone: 'warning' | 'danger')}
  <ul class={['issues', tone]}>
    {#each list as i (i.field + i.code)}
      <li>
        <span class="ico"><Icon name="alert" size={16} /></span>
        <span>{issueText(i)} <span class="field">{i.field}</span></span>
      </li>
    {/each}
  </ul>
{/snippet}

{#snippet kv(label: string, value: string, mono = false)}
  <div class="kv"><span>{label}</span><span class={[mono && 'mono']}>{value}</span></div>
{/snippet}

{#if phase === 'loading' || phase === 'finishing'}
  <Skeleton lines={6} announce />
{:else if phase === 'failed'}
  {const text = $derived(errText(loadError!, t('error.title', { what: t('setup.review.loadWhat') })))}
  <Banner tone="danger" title={text.title}>
    {text.body}
    {#snippet actions()}
      <Button icon="refresh" onclick={() => void load()}>{t('common.retry')}</Button>
    {/snippet}
  </Banner>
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
    {#if apply.error && (apply.error.action === 'keep' || apply.error.action === 'revert')}
      {const e = $derived(errText(apply.error.error, t(`apply.error.${apply.error.action}`)))}
      <Banner tone="danger" title={e.title}>{e.body}</Banner>
    {/if}
    {#if reconnect}
      <Reconnect {reconnect} password={homeKey} {confirming} />
    {:else}
      <p class="note">{t('setup.review.applying.note')}</p>
    {/if}
  </div>
{:else if phase === 'done'}
  <div class="stack">
    {#if finishError}
      {const e = $derived(errText(finishError, t('setup.review.finishFailed')))}
      <Banner tone="danger" title={t('setup.review.finishFailed')}>
        {e.body}
        {#snippet actions()}
          <Button icon="refresh" onclick={() => void finish()}>{t('common.retry')}</Button>
        {/snippet}
      </Banner>
    {:else}
      <Banner tone="success" title={t('setup.review.done.title')}>
        {t('setup.review.done.body')}
        {#snippet actions()}
          <Button variant="primary" iconEnd="chevron-right" onclick={toDashboard}>
            {t('setup.review.done.dashboard')}
          </Button>
        {/snippet}
      </Banner>
      <WantedPackages />
    {/if}
    {#if reconnect}
      <p class="note">{t('setup.review.done.rejoin')}</p>
      <Reconnect {reconnect} password={homeKey} confirming={false} />
    {/if}
  </div>
{:else if plan && validation}
  <div class="stack">
    {#if outcome}
      <Banner tone={outcome.tone === 'success' ? 'info' : outcome.tone} title={outcome.title}>
        {outcome.body}
        {t('setup.review.outcome.kept')}
      </Banner>
    {/if}
    {#if actionError}
      <Banner tone="danger" title={actionError.title}>{actionError.body}</Banner>
    {/if}
    {#if errors.length}
      <Banner
        tone="danger"
        title={t(errors.length === 1 ? 'setup.review.errors.one' : 'setup.review.errors.other', {
          n: errors.length,
        })}
      >
        {t('setup.review.errors.body')}
        <ul class="issues danger">
          {#each errors as i (i.field + i.code)}
            {const step = $derived(stepFor(i.step, shownIds))}
            <li>
              <span>
                <strong>{stepLabel(step)}:</strong>
                {issueText(i)}
                <span class="field">{i.field}</span>
              </span>
              <Button
                variant="ghost"
                size="sm"
                aria-label={t('setup.review.editStep', { step: stepLabel(step) })}
                onclick={() => goTo(step)}
              >
                {t('setup.review.edit')}
              </Button>
            </li>
          {/each}
        </ul>
      </Banner>
    {:else}
      <Banner tone="info" title={t('setup.review.safe.title')}>
        {t('setup.review.safe.body')}
      </Banner>
    {/if}

    {#if changes.length}
      <details class="changes">
        <summary>
          <Icon name="chevron-right" size={16} />
          {t('setup.review.changes', { n: changes.length })}
        </summary>
        <pre>{changes.map(rawLine).join('\n')}</pre>
      </details>
    {:else if validation.valid}
      <p class="note">{t('setup.review.noChanges')}</p>
    {/if}

    <div class="grid">
      <Card title={stepLabel('admin')}>
        {#snippet action()}{@render edit('admin')}{/snippet}
        <div>
          <div class="kv">
            <span>{t('setup.review.admin.password')}</span>
            {#if plan.admin.password}
              <Badge tone="success">{t('setup.review.admin.new')}</Badge>
            {:else}
              <Badge tone="neutral">{t('setup.review.admin.unchanged')}</Badge>
            {/if}
          </div>
          {@render kv(t('setup.review.admin.usedFor'), t('setup.review.admin.usedForValue'))}
          {@render kv(
            t('setup.review.admin.keyOnly'),
            t(plan.admin.ssh.key_only ? 'setup.review.on' : 'setup.review.off'),
          )}
          {@render kv(t('setup.review.admin.keys'), String(plan.admin.ssh.keys.length))}
        </div>
        {#if issuesOf(warnings, 'admin').length}{@render issueList(
            issuesOf(warnings, 'admin'),
            'warning',
          )}{/if}
      </Card>

      {#if plan.ports}
        <Card title={t('setup.review.ports.title')}>
          {#snippet action()}{@render edit('ports')}{/snippet}
          {#if panel.length && panel.length <= DENSE}
            <PortPanel size="sm" ports={panel} label={t('setup.review.ports.panel')} />
          {/if}
          <span class="small muted">{portsLine(roles)}</span>
          {#if issuesOf(warnings, 'ports').length}{@render issueList(
              issuesOf(warnings, 'ports'),
              'warning',
            )}{/if}
        </Card>
      {/if}

      {#if plan.internet}
        {const inet = $derived(plan.internet)}
        <Card title={stepLabel('internet')} meta={internetMeta}>
          {#snippet action()}{#if !isSwitch}{@render edit('internet')}{/if}{/snippet}
          <div>
            {#if isSwitch}<p class="small muted">{t('setup.review.internet.switchText')}</p>{/if}
            {#each inet.uplinks as u (u.interface)}
              <div class="kv">
                <RoleTag role={u.interface} />
                <strong>{uplinkName(u, ports, roles)}</strong>
                <span class="muted">
                  {uplinkNote(u, inet.mode === 'dual' ? priorityOf(u.interface) : undefined)}
                </span>
              </div>
            {/each}
            {#if inet.wwan}
              <div class="kv">
                <RoleTag role="wan">{t('setup.review.internet.wifiTag')}</RoleTag>
                <strong>{inet.wwan.ssid}</strong>
                <span class="muted">
                  {inet.wwan.backup
                    ? t('setup.review.internet.backup')
                    : inet.wwan.bridge
                      ? t('setup.review.internet.bridge')
                      : t('setup.review.internet.wifi')}
                </span>
              </div>
            {/if}
            {#if inet.mode === 'satellite' && inet.satellite}
              <!-- mesh (#250) -->
              <div class="kv">
                <RoleTag role="lan">{t('setup.review.internet.satelliteTag')}</RoleTag>
                <strong>{mainOfCode(inet.satellite.code) ?? t('mesh.theMain')}</strong>
                <span class="muted">{t(`mesh.backhaul.${inet.satellite.backhaul}`)}</span>
              </div>
            {/if}
            {#if inet.mode === 'dual' && inet.dual?.track_ip.length}
              {@render kv(t('setup.review.internet.checks'), inet.dual.track_ip.join(' / '), true)}
            {/if}
          </div>
          {#if issuesOf(warnings, 'internet').length}{@render issueList(
              issuesOf(warnings, 'internet'),
              'warning',
            )}{/if}
        </Card>
      {/if}

      {#if plan.lan && !['satellite', 'ap', 'switch'].includes(plan.internet?.mode ?? '')}
        {const lan = $derived(plan.lan)}
        <Card title={t('setup.review.lan.title')}>
          {#snippet action()}{@render edit('lan')}{/snippet}
          <div>
            {@render kv(t('setup.review.lan.router'), `${lan.address}/${lan.mask}`, true)}
            {@render kv(
              t('setup.review.lan.devices'),
              t('setup.review.lan.devicesValue', {
                start: tail(lan.dhcp.start),
                end: tail(lan.dhcp.end),
                n: lan.dhcp.leasetime,
              }),
            )}
            {@render kv(t('setup.review.lan.domain'), lan.domain, true)}
            {@render kv(t('setup.review.lan.dns'), dnsText)}
            {#if lan.guest}
              {@render kv(t('setup.review.wifi.guest'), `${lan.guest.address}/${lan.guest.mask}`, true)}
            {/if}
            {#if lan.iot}
              {@render kv(t('setup.review.wifi.iot'), `${lan.iot.address}/${lan.iot.mask}`, true)}
            {/if}
          </div>
          {#if issuesOf(warnings, 'lan').length}{@render issueList(issuesOf(warnings, 'lan'), 'warning')}{/if}
        </Card>
      {/if}

      {#if plan.wifi && plan.internet?.mode !== 'satellite' && (!isSwitch || wizard.radios)}
        {const wifi = $derived(plan.wifi)}
        <Card title={stepLabel('wifi')} meta={wifi.country}>
          {#snippet action()}{@render edit('wifi')}{/snippet}
          <div>
            {#each ['lan', 'guest', 'iot'] as const as id (id)}
              {const n = $derived(wifi.networks.find((x) => x.network === id))}
              <div class="kv">
                <RoleTag role={NET_ROLE[id]}>{t(NET_NAME[id])}</RoleTag>
                {#if n}
                  <strong>{n.ssid}</strong>
                  <!-- access point mode (#345): Guest and Smart home stay off, unless on the cable (#353) -->
                  {#if n.enabled && (id === 'lan' || plan.internet?.mode !== 'ap' || plan.internet.ap?.side)}
                    <span class="muted">
                      {t('setup.review.wifi.bands', {
                        bands: n.bands.map((b) => BAND[b]).join(' + '),
                        enc: encryptionName(n.encryption),
                      })}
                    </span>
                  {:else}
                    <Badge tone="neutral">{t('setup.review.off')}</Badge>
                  {/if}
                {:else}
                  <span class="muted">{t('setup.review.wifi.notAdded')}</span>
                {/if}
              </div>
            {/each}
          </div>
          {#if issuesOf(warnings, 'wifi').length}{@render issueList(
              issuesOf(warnings, 'wifi'),
              'warning',
            )}{/if}
        </Card>
      {/if}

      <Card title={stepLabel('system')}>
        {#snippet action()}{@render edit('system')}{/snippet}
        <div>
          {@render kv(t('setup.review.system.name'), plan.system.hostname, true)}
          {@render kv(t('setup.review.system.zone'), plan.system.zonename)}
          <div class="kv">
            <span>{t('setup.review.system.updates')}</span>
            {#if plan.system.update_check}
              <Badge tone="success">{t('setup.review.system.updatesOn')}</Badge>
            {:else}
              <span>{t('setup.review.off')}</span>
            {/if}
          </div>
          {@render kv(t('setup.review.system.telemetry'), t('setup.review.system.telemetryValue'))}
        </div>
        {#if issuesOf(warnings, 'system').length}{@render issueList(
            issuesOf(warnings, 'system'),
            'warning',
          )}{/if}
      </Card>

      <!-- router packages (#403) -->
      <RouterPackages
        {plan}
        onchange={(all) => {
          setSection('review', { router_packages: all });
          void validate();
        }}
      />
    </div>

    {#if looseWarnings.length}
      {@render issueList(looseWarnings, 'warning')}
    {/if}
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
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .kv {
    display: flex;
    align-items: center;
    gap: 10px;
    min-height: 34px;
    font-size: 13px;
    border-bottom: 1px solid var(--border);
  }
  .kv:last-child {
    border-bottom: 0;
  }
  .kv > :global(:first-child:not(.role)) {
    width: 96px;
    flex-shrink: 0;
    color: var(--ink-muted);
  }
  .kv > :global(:last-child) {
    margin-left: auto;
    text-align: right;
  }
  .kv strong {
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .mono,
  .field,
  pre {
    font-family: var(--font-mono);
  }
  .mono {
    font-size: 12px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
    line-height: 16px;
  }
  .note {
    margin: 0;
    font-size: 14px;
    color: var(--ink-muted);
  }
  .issues {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
    font-size: 13px;
    line-height: 18px;
    color: var(--ink);
  }
  .banner-issues,
  .issues.danger {
    margin-top: 8px;
  }
  .issues li {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .issues.danger li {
    justify-content: space-between;
  }
  .issues .ico {
    display: inline-flex;
    color: var(--warning);
    flex-shrink: 0;
  }
  .field {
    font-size: 11px;
    color: var(--ink-muted);
  }
  .changes {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
  }
  .changes summary {
    display: flex;
    align-items: center;
    gap: 10px;
    min-height: 44px;
    padding: 0 16px;
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
    list-style: none;
    color: var(--ink);
  }
  .changes summary::-webkit-details-marker {
    display: none;
  }
  .changes[open] summary > :global(svg) {
    transform: rotate(90deg);
  }
  .changes summary:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
    border-radius: var(--radius-lg);
  }
  pre {
    margin: 0 16px 16px;
    padding: 10px 12px;
    max-height: 320px;
    overflow: auto;
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    background: var(--surface-sunken);
    border-radius: var(--radius-sm);
    color: var(--ink);
  }

  @media (max-width: 1199.98px) {
    .grid {
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
  }
  @media (max-width: 639.98px) {
    .grid {
      grid-template-columns: minmax(0, 1fr);
    }
    .stack :global(.btn) {
      min-height: 44px;
    }
  }
</style>
