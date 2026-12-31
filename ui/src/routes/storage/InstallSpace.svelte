<!--
  @component
  install space (#251): "Space for apps" on the USB & sharing screen. Shows the overlay (where packages go),
  lets a drive or unused flash become it (extroot: block-mount, format or new UBI volume, copy, fstab,
  restart) and turns that off again. The flash part is a read-only report first: Orbo offers an action
  only for free LEBs of the firmware's UBI device, and lists every other partition as left alone.
-->
<script lang="ts">
  import { onDestroy } from 'svelte';
  import { backend, type StorageDrive, type StorageSpace } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { bytes, driveName } from './model';
  import {
    eligibleDrives,
    flashNotes,
    jobFailed,
    jobRunning,
    overlayPct,
    partStatus,
    roleKey,
    times,
    unusedOrboVolume,
  } from './space';

  interface Props {
    /** The drive list (`orbo.storage status`). */
    drives: StorageDrive[];
  }

  let { drives }: Props = $props();

  const space = resource(() => backend.storage.space(), { poll: 15_000 });
  const sp = $derived(space.data);
  const ex = $derived(sp?.extroot);
  const offer = $derived(sp?.flash.offer ?? null);
  const candidates = $derived(eligibleDrives(drives, sp));
  const notes = $derived(flashNotes(sp));
  const orboVol = $derived(unusedOrboVolume(sp));
  const where = $derived(
    ex?.kind === 'flash'
      ? t('storage.space.whereFlash')
      : t('storage.space.whereDrive', {
          name: (() => {
            const d = drives.find((x) => x.device === ex?.device);
            return d ? driveName(d) : (ex?.device ?? '').replace(/^\/dev\//, '');
          })(),
        }),
  );

  // Follow a running job closely.
  let timer: ReturnType<typeof setTimeout> | undefined;
  $effect(() => {
    if (!jobRunning(sp)) return;
    clearTimeout(timer);
    timer = setTimeout(() => void space.reload(), 1000);
  });
  onDestroy(() => clearTimeout(timer));

  // Reload after an install (the tools the actions need).
  let seenInstall: string | null = null;
  $effect(() => {
    const k = `${features.installs.extroot?.phase}:${features.installs.ubi?.phase}`;
    if (seenInstall !== null && k !== seenInstall) void space.reload();
    seenInstall = k;
  });

  let busy = $state(false);
  let failure = $state<string | null>(null);
  let wantDrive = $state<StorageDrive | null>(null);
  let wantFlash = $state(false);
  let confirmDrive = $state<StorageDrive | null>(null);
  let understood = $state(false);
  let confirmFlash = $state(false);
  let confirmStop = $state(false);

  function done(
    r: { ok: true; data: StorageSpace } | { ok: false; error: Parameters<typeof describeError>[0] },
  ) {
    busy = false;
    if (r.ok) {
      space.data = r.data;
      failure = null;
      return true;
    }
    const d = describeError(r.error);
    const f = r.error.fields ?? {};
    failure =
      f.device === 'too-small'
        ? t('storage.space.err.tooSmall')
        : f.job === 'apk'
          ? t('storage.space.err.apk')
          : f.size === 'changed'
            ? t('storage.space.err.changed')
            : `${d.reason} ${d.fix}`;
    void space.reload();
    return false;
  }

  async function useDrive() {
    const d = confirmDrive;
    if (!d) return;
    busy = true;
    const r = await backend.storage.useDrive(d.device, d.device);
    confirmDrive = null;
    understood = false;
    wantDrive = null;
    done(r);
  }

  async function useFlash() {
    if (!offer) return;
    busy = true;
    const r = await backend.storage.useFlash(offer.size);
    confirmFlash = false;
    wantFlash = false;
    done(r);
  }

  async function stop() {
    busy = true;
    const r = await backend.storage.stopExtra();
    confirmStop = false;
    if (done(r)) toast({ tone: 'success', title: t('storage.space.stopped') });
  }

  async function removeVolume() {
    busy = true;
    done(await backend.storage.removeVolume());
  }

  async function restart() {
    const r = await backend.system.reboot();
    if (r.ok)
      toast({ tone: 'info', title: t('maint.restart.rebooting'), body: t('maint.restart.rebootingBody') });
    else toast({ tone: 'danger', title: t('maint.restart.failed'), body: describeError(r.error).reason });
  }

  const stepText = $derived(sp?.job ? t(`storage.space.step.${sp.job.step}`) : '');
</script>

<Card
  title={t('storage.space.title')}
  meta={sp?.overlay
    ? t('storage.space.meta', { free: bytes(sp.overlay.free), size: bytes(sp.overlay.size) })
    : undefined}
>
  {#if !sp}
    {#if space.error}
      <ErrorBanner
        error={space.error}
        what={t('storage.space.what')}
        at={space.failedAt}
        retrying={space.refreshing}
        onRetry={space.reload}
      />
    {:else}
      <p class="muted small">{t('common.loading')}</p>
    {/if}
  {:else}
    {#if sp.overlay}
      <Meter
        value={overlayPct(sp)}
        label={t('storage.space.used')}
        tone={overlayPct(sp) >= 90 ? 'danger' : undefined}
      />
      <span class="muted small">
        {sp.overlay.extroot ? t('storage.space.onExtra', { where }) : t('storage.space.onFlash')}
      </span>
    {:else}
      <p class="muted small">{t('storage.space.noOverlay')}</p>
    {/if}

    <!-- Orbo's extroot -->
    {#if ex?.state === 'pending'}
      <Banner tone="info" title={t('storage.space.pending', { where })}>
        {t('storage.space.pendingText')}
        {#snippet actions()}
          <Button size="sm" variant="primary" icon="power" onclick={restart}>
            {t('storage.space.restart')}
          </Button>
          <Button size="sm" variant="ghost" onclick={stop} disabled={busy}>
            {t('storage.space.cancel')}
          </Button>
        {/snippet}
      </Banner>
    {:else if ex?.state === 'active'}
      {#if ex.kind === 'drive'}
        <Banner tone="warning" title={t('storage.space.keepPlugged')}>
          {t('storage.space.keepPluggedText')}
        </Banner>
      {/if}
      {#if ex.revertable}
        <div class="row">
          <Button size="sm" variant="danger-quiet" onclick={() => (confirmStop = true)} disabled={busy}>
            {t('storage.space.stop')}
          </Button>
        </div>
      {:else}
        <p class="muted tiny">{t('storage.space.notRevertable')}</p>
      {/if}
    {:else if ex?.state === 'missing'}
      <Banner tone="warning" title={t('storage.space.missing', { where })}>
        {t('storage.space.missingText')}
        {#snippet actions()}
          <Button size="sm" icon="power" onclick={restart}>{t('storage.space.restart')}</Button>
          <Button size="sm" variant="danger-quiet" onclick={stop} disabled={busy}>
            {t('storage.space.stop')}
          </Button>
        {/snippet}
      </Banner>
    {:else if ex?.state === 'stopping'}
      <Banner tone="info" title={t('storage.space.stopping')}>
        {t('storage.space.stoppingText')}
        {#snippet actions()}
          <Button size="sm" variant="primary" icon="power" onclick={restart}>
            {t('storage.space.restart')}
          </Button>
        {/snippet}
      </Banner>
    {:else if ex?.state === 'manual'}
      <Banner tone="info">{t('storage.space.manual')}</Banner>
    {/if}

    {#if jobRunning(sp)}
      <div class="job" role="status">
        <strong>{t('storage.space.working')}</strong>
        <span class="muted small">{stepText}</span>
      </div>
    {:else if jobFailed(sp)}
      <Banner tone="danger" title={t('storage.space.failed')}>
        {t(`storage.space.jobError.${sp.job?.error}`) === `storage.space.jobError.${sp.job?.error}`
          ? t('storage.space.jobError.other', { code: sp.job?.error ?? '' })
          : t(`storage.space.jobError.${sp.job?.error}`)}
      </Banner>
    {/if}

    {#if failure}
      <Banner tone="danger" flat>{failure}</Banner>
    {/if}

    {#if ex?.state === 'off' && !jobRunning(sp)}
      <!-- A drive -->
      <section class="part" aria-labelledby="space-drive">
        <h3 id="space-drive" class="sub">{t('storage.space.drive.title')}</h3>
        {#if ex.blocked === 'no-overlay'}
          <p class="muted small">{t('storage.space.noOverlay')}</p>
        {:else if !candidates.length}
          <p class="muted small">{t('storage.space.drive.none')}</p>
        {:else}
          <p class="muted small">{t('storage.space.drive.text')}</p>
          <ul class="list">
            {#each candidates as d (d.device)}
              <li>
                <span class="grow">
                  <strong>{driveName(d)}</strong>
                  <span class="muted small">{bytes(d.size ?? 0)}</span>
                </span>
                <Button
                  size="sm"
                  onclick={() => (wantDrive = wantDrive?.device === d.device ? null : d)}
                  aria-expanded={wantDrive?.device === d.device}
                  disabled={busy}
                >
                  {t('storage.space.drive.use', { name: driveName(d) })}
                </Button>
              </li>
            {/each}
          </ul>
          {#if wantDrive}
            {const d = $derived(wantDrive)}
            <FeatureGate feature="extroot">
              <div class="row">
                <Button variant="primary" size="sm" onclick={() => (confirmDrive = d)} disabled={busy}>
                  {t('storage.space.drive.next', { name: driveName(d) })}
                </Button>
              </div>
            </FeatureGate>
          {/if}
        {/if}
      </section>

      <!-- Unused flash -->
      <section class="part" aria-labelledby="space-flash">
        <h3 id="space-flash" class="sub">{t('storage.space.flash.title')}</h3>
        {#if offer}
          <p class="small">
            {t('storage.space.flash.offer', { size: bytes(offer.size), times: times(offer.size, sp) })}
          </p>
          <p class="muted tiny">{t('storage.space.flash.reserve')}</p>
          {#if !wantFlash}
            <div class="row">
              <Button size="sm" onclick={() => (wantFlash = true)} disabled={busy}>
                {t('storage.space.flash.use', { size: bytes(offer.size) })}
              </Button>
            </div>
          {:else}
            <FeatureGate feature="ubi">
              <div class="row">
                <Button variant="primary" size="sm" onclick={() => (confirmFlash = true)} disabled={busy}>
                  {t('storage.space.flash.next', { size: bytes(offer.size) })}
                </Button>
              </div>
            </FeatureGate>
          {/if}
        {:else}
          <p class="small">{t('storage.space.flash.none')}</p>
        {/if}
        {#each notes as n (n)}
          <p class="muted small">{t(`storage.space.note.${n}`)}</p>
        {/each}
        {#if orboVol}
          <div class="row">
            <span class="muted small grow">
              {t('storage.space.flash.orboVol', { size: bytes(orboVol.size) })}
            </span>
            <Button size="sm" variant="danger-quiet" onclick={removeVolume} disabled={busy}>
              {t('storage.space.flash.remove')}
            </Button>
          </div>
        {/if}
      </section>
    {/if}

    {#if sp.flash.parts.length || sp.flash.ubi.length}
      <details class="details">
        <summary>{t('storage.space.found')}</summary>
        <p class="muted tiny">{t('storage.space.readOnly')}</p>
        {#if sp.flash.parts.length}
          <table class="parts" aria-label={t('storage.space.parts')}>
            <thead>
              <tr>
                <th scope="col">{t('storage.space.col.name')}</th>
                <th scope="col">{t('storage.space.col.size')}</th>
                <th scope="col">{t('storage.space.col.what')}</th>
                <th scope="col">{t('storage.space.col.status')}</th>
              </tr>
            </thead>
            <tbody>
              {#each sp.flash.parts as p (p.index)}
                <tr>
                  <td class="mono">{p.name}</td>
                  <td class="num">{bytes(p.size)}</td>
                  <td>{t(roleKey(p))}</td>
                  <td>
                    <Badge
                      tone={partStatus(p) === 'unused' || partStatus(p) === 'image' ? 'neutral' : 'success'}
                      dot={false}
                    >
                      {t(`storage.space.status.${partStatus(p)}`, { ubi: p.ubi ?? '' })}
                    </Badge>
                  </td>
                </tr>
              {/each}
            </tbody>
          </table>
        {/if}
        {#each sp.flash.ubi as u (u.device)}
          <div class="ubi">
            <strong class="mono">{u.device}</strong>
            <span class="muted small">
              {t('storage.space.ubi', { size: bytes(u.size), free: bytes(u.free) })}
            </span>
            <ul class="vols" aria-label={t('storage.space.volumes', { ubi: u.device })}>
              {#each u.volumes as v (v.id)}
                <li>
                  <span class="mono">{v.name}</span>
                  <span class="muted small num">{bytes(v.size)}</span>
                  <span class="muted small">{t(`storage.space.vol.${v.role}`)}</span>
                </li>
              {/each}
            </ul>
          </div>
        {/each}
      </details>
    {/if}
  {/if}
</Card>

<Modal
  open={!!confirmDrive}
  title={t('storage.space.drive.confirmTitle', { name: confirmDrive ? driveName(confirmDrive) : '' })}
  tone="danger"
  icon="alert"
  {busy}
  onClose={() => {
    confirmDrive = null;
    understood = false;
  }}
>
  {#if confirmDrive}
    {const n = $derived(driveName(confirmDrive))}
    <ul class="steps small">
      <li>{t('storage.space.drive.erase', { name: n })}</li>
      <li>{t('storage.space.drive.copy')}</li>
      <li>{t('storage.space.drive.plugged')}</li>
      <li>{t('storage.space.drive.undo')}</li>
    </ul>
    <label class="check small">
      <input type="checkbox" bind:checked={understood} />
      {t('storage.space.drive.understand', { name: n })}
    </label>
  {/if}
  {#snippet footer()}
    <Button
      variant="ghost"
      onclick={() => {
        confirmDrive = null;
        understood = false;
      }}
    >
      {t('storage.space.cancel')}
    </Button>
    <Button variant="danger" disabled={!understood || busy} onclick={useDrive}>
      {t('storage.space.drive.confirm', { name: confirmDrive ? driveName(confirmDrive) : '' })}
    </Button>
  {/snippet}
</Modal>

<Modal
  open={confirmFlash}
  title={t('storage.space.flash.confirmTitle')}
  {busy}
  onClose={() => (confirmFlash = false)}
>
  <ul class="steps small">
    <li>{t('storage.space.flash.step1', { size: offer ? bytes(offer.size) : '' })}</li>
    <li>{t('storage.space.drive.copy')}</li>
    <li>{t('storage.space.flash.step3')}</li>
    <li>{t('storage.space.flash.undo')}</li>
  </ul>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (confirmFlash = false)}>{t('storage.space.cancel')}</Button>
    <Button variant="primary" disabled={busy} onclick={useFlash}>{t('storage.space.flash.confirm')}</Button>
  {/snippet}
</Modal>

<Modal open={confirmStop} title={t('storage.space.stopTitle')} {busy} onClose={() => (confirmStop = false)}>
  <p class="small">{t('storage.space.stopText')}</p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (confirmStop = false)}>{t('storage.space.cancel')}</Button>
    <Button variant="danger" disabled={busy} onclick={stop}>{t('storage.space.stop')}</Button>
  {/snippet}
</Modal>

<style>
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 19px;
    margin: 0;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .row {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .grow {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .part {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding-top: 12px;
    border-top: 1px solid var(--border);
  }
  .sub {
    margin: 0;
    font-size: 14px;
    font-weight: 600;
  }
  .list,
  .vols {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .list li {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 8px 0;
  }
  .vols li {
    display: flex;
    gap: 12px;
    padding: 2px 0;
  }
  .job {
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .details summary {
    cursor: pointer;
    font-size: 13px;
    color: var(--accent);
  }
  .details {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .parts {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
    margin-top: 8px;
  }
  .parts th,
  .parts td {
    text-align: left;
    padding: 4px 8px 4px 0;
    border-bottom: 1px solid var(--border);
  }
  .parts th {
    color: var(--ink-muted);
    font-weight: 500;
  }
  .ubi {
    display: flex;
    flex-direction: column;
    gap: 2px;
    margin-top: 8px;
  }
  .steps {
    margin: 0 0 12px;
    padding-left: 20px;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .check {
    display: flex;
    align-items: center;
    gap: 8px;
  }
</style>
