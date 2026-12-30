<!--
  @component
  Maintenance (#65): backup download and restore (staged through safe apply, so a bad backup rolls
  back), firmware upgrade from an uploaded image that the router checks before flashing (keep
  settings on by default) or built online with the installed packages (#252, OnlineUpgrade), the scheduled restart, restarting the router or only Wi-Fi, and the factory
  reset behind a typed confirmation. Everything goes through `orbo.system` (#66).
-->
<script lang="ts">
  import { backend, type FirmwareCheck, type RebootDay, type SystemUpload } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import OnlineUpgrade from './OnlineUpgrade.svelte'; // firmware (#252)
  import { fromBase64, saveFile, upload } from './upload';
  import AutoBackups from './AutoBackups.svelte'; // backups (#255)
  import LedsCard from './LedsCard.svelte'; // lights (#400)

  const status = resource(() => backend.maintenance.status());
  const board = resource(() => backend.system.board());
  const info = resource(() => backend.system.info(), { poll: 60_000 });

  const st = $derived(status.data);
  const duration = (s: number) => {
    const d = Math.floor(s / 86400);
    const h = Math.floor((s % 86400) / 3600);
    return d ? t('maint.uptime.dh', { d, h }) : t('maint.uptime.h', { h, m: Math.floor((s % 3600) / 60) });
  };

  /* ── backup ────────────────────────────────────────────────────────── */

  let backingUp = $state(false);
  let lastBackup = $state<{ name: string; size: number } | null>(null);
  async function downloadBackup() {
    backingUp = true;
    const r = await backend.maintenance.backup();
    backingUp = false;
    if (!r.ok)
      return toast({ tone: 'danger', title: t('maint.backup.failed'), body: describeError(r.error).reason });
    saveFile(r.data.name, fromBase64(r.data.data));
    lastBackup = { name: r.data.name, size: r.data.size };
    toast({ tone: 'success', title: t('maint.backup.done'), body: r.data.name });
  }

  type Phase = { kind: 'idle' } | { kind: 'uploading'; sent: number; total: number } | { kind: 'working' };
  let restorePhase = $state<Phase>({ kind: 'idle' });
  let restoreError = $state<string | null>(null);
  let dragging = $state(false);

  async function restore(file: File) {
    restoreError = null;
    if (!st) return;
    if (file.size > st.backup_max) {
      restoreError = t('maint.restore.tooBig', { max: formatSize(st.backup_max) });
      return;
    }
    const data = new Uint8Array(await file.arrayBuffer());
    restorePhase = { kind: 'uploading', sent: 0, total: data.length };
    const u = await upload(backend, 'backup', data, {
      chunkMax: st.chunk_max,
      onProgress: (sent, total) => (restorePhase = { kind: 'uploading', sent, total }),
    });
    if (!u.ok) {
      restorePhase = { kind: 'idle' };
      restoreError =
        u.error.fields?.data === 'bad-value' ? t('maint.restore.notBackup') : describeError(u.error).reason;
      return;
    }
    restorePhase = { kind: 'working' };
    const r = await backend.wizard.restore({ upload: true });
    restorePhase = { kind: 'idle' };
    void status.reload();
    if (!r.ok) {
      restoreError =
        r.error.kind === 'conflict'
          ? t('apply.conflict.stage')
          : r.error.fields?.archive === 'bad-value'
            ? t('maint.restore.notBackup')
            : describeError(r.error).reason;
      return;
    }
    // The change set was staged outside the apply store: let the pending banner pick it up.
    void apply.refresh();
    toast({
      tone: 'info',
      title: t('maint.restore.staged', { count: r.data.configs.length }),
      body: t('maint.restore.stagedBody'),
    });
  }

  function onPick(e: Event) {
    const f = (e.currentTarget as HTMLInputElement).files?.[0];
    (e.currentTarget as HTMLInputElement).value = '';
    if (f) void restore(f);
  }
  function onDrop(e: DragEvent) {
    e.preventDefault();
    dragging = false;
    const f = e.dataTransfer?.files?.[0];
    if (f) void restore(f);
  }

  /* ── firmware ──────────────────────────────────────────────────────── */

  let fwPhase = $state<Phase>({ kind: 'idle' });
  let fwName = $state('');
  let fwError = $state<string | null>(null);
  let keep = $state(true);
  let confirmFlash = $state(false);
  let flashing = $state(false);
  const fw = $derived(st?.upload?.kind === 'firmware' ? st.upload : null);
  const check = $derived<FirmwareCheck | undefined>(fw?.check);

  async function uploadFirmware(file: File) {
    fwError = null;
    if (!st) return;
    if (file.size > st.upload_max) {
      fwError = t('maint.fw.tooBig', { max: formatSize(st.upload_max) });
      return;
    }
    fwName = file.name;
    const data = new Uint8Array(await file.arrayBuffer());
    fwPhase = { kind: 'uploading', sent: 0, total: data.length };
    const u = await upload(backend, 'firmware', data, {
      chunkMax: st.chunk_max,
      onProgress: (sent, total) => (fwPhase = { kind: 'uploading', sent, total }),
    });
    if (!u.ok) {
      fwPhase = { kind: 'idle' };
      fwError = describeError(u.error).reason;
      return;
    }
    fwPhase = { kind: 'working' };
    const c = await backend.maintenance.firmwareCheck();
    fwPhase = { kind: 'idle' };
    if (!c.ok) fwError = describeError(c.error).reason;
    await status.reload();
  }
  function onFirmware(e: Event) {
    const f = (e.currentTarget as HTMLInputElement).files?.[0];
    (e.currentTarget as HTMLInputElement).value = '';
    if (f) void uploadFirmware(f);
  }
  async function cancelFirmware() {
    await backend.maintenance.uploadCancel();
    fwName = '';
    await status.reload();
  }
  async function flash() {
    flashing = true;
    const r = await backend.maintenance.sysupgrade({ keep });
    if (!r.ok) {
      flashing = false;
      confirmFlash = false;
      fwError = describeError(r.error).reason;
      return;
    }
    confirmFlash = false;
    toast({ tone: 'info', title: t('maint.fw.flashing'), body: t('maint.fw.flashingBody') });
  }

  /* ── scheduled reboot ──────────────────────────────────────────────── */

  let sEnabled = $state(false);
  let sDay = $state<RebootDay>('sun');
  let sTime = $state('04:00');
  let schedKey = '';
  $effect(() => {
    const r = st?.reboot;
    if (!r) return;
    const k = `${r.enabled}${r.day}${r.time}`;
    if (k !== schedKey) {
      schedKey = k;
      sEnabled = r.enabled;
      sDay = r.day;
      sTime = r.time;
    }
  });
  const schedDirty = $derived(
    !!st && (st.reboot.enabled !== sEnabled || st.reboot.day !== sDay || st.reboot.time !== sTime),
  );
  const DAYS: RebootDay[] = ['daily', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
  const TIMES = Array.from({ length: 24 }, (_, h) => `${String(h).padStart(2, '0')}:00`);
  async function saveSchedule() {
    const r = await backend.maintenance.setSchedule({ enabled: sEnabled, day: sDay, time: sTime });
    if (r.ok) {
      await status.reload();
      toast({ tone: 'success', title: t(sEnabled ? 'maint.sched.saved' : 'maint.sched.off') });
    } else toast({ tone: 'danger', title: t('maint.sched.failed'), body: describeError(r.error).reason });
  }
  const nextText = $derived.by(() => {
    const n = st?.reboot.next;
    if (!st?.reboot.enabled || !n) return null;
    const d = new Date(n * 1000);
    return t('maint.sched.next', {
      when: d.toLocaleString([], {
        weekday: 'short',
        day: 'numeric',
        month: 'short',
        hour: '2-digit',
        minute: '2-digit',
        hourCycle: 'h23',
      }),
    });
  });
  const cronLine = $derived.by(() => {
    if (!sEnabled) return t('maint.sched.noLine');
    const [h, m] = sTime.split(':').map(Number);
    const dow =
      sDay === 'daily' ? '*' : String(['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'].indexOf(sDay));
    return `${m} ${h} * * ${dow} sleep 70 && touch /etc/banner && reboot # orbo-reboot`;
  });

  /* ── restart, reset ────────────────────────────────────────────────── */

  let confirmReboot = $state(false);
  async function reboot() {
    const r = await backend.system.reboot();
    confirmReboot = false;
    if (r.ok)
      toast({ tone: 'info', title: t('maint.restart.rebooting'), body: t('maint.restart.rebootingBody') });
    else toast({ tone: 'danger', title: t('maint.restart.failed'), body: describeError(r.error).reason });
  }
  async function restartWifi() {
    const r = await backend.maintenance.restartWifi();
    if (r.ok) toast({ tone: 'info', title: t('maint.restart.wifi'), body: t('maint.restart.wifiBody') });
    else toast({ tone: 'danger', title: t('maint.restart.failed'), body: describeError(r.error).reason });
  }

  let confirmReset = $state(false);
  let typed = $state('');
  const WORD = t('maint.reset.word');
  async function reset() {
    if (typed.trim().toLowerCase() !== WORD.toLowerCase()) return;
    const r = await backend.maintenance.factoryReset();
    confirmReset = false;
    typed = '';
    if (r.ok) toast({ tone: 'warning', title: t('maint.reset.started'), body: t('maint.reset.startedBody') });
    else toast({ tone: 'danger', title: t('maint.reset.failed'), body: describeError(r.error).reason });
  }

  const pct = (p: Phase) => (p.kind === 'uploading' && p.total ? Math.round((p.sent / p.total) * 100) : 0);
  const fwState = (u: SystemUpload | null) =>
    u?.state === 'flashing' ? 'flashing' : u?.check ? (u.check.ok ? 'ok' : 'bad') : u ? 'unchecked' : 'none';
</script>

{#if status.status === 'loading' && !st}
  <LoadingSkeleton shape="grid" count={4} what={t('maint.what')} />
{:else if !st}
  {#if status.error}
    <ErrorBanner
      error={status.error}
      what={t('maint.what')}
      reassure
      at={status.failedAt}
      retrying={status.refreshing}
      onRetry={status.reload}
    />
  {/if}
{:else}
  <h2 class="title">
    {board.data
      ? t('maint.head', {
          version: board.data.release.version,
          uptime: info.data ? duration(info.data.uptime) : '…',
        })
      : t('maint.title')}
  </h2>

  <div class="grid">
    <div class="w6">
      <Card title={t('maint.backup.title')}>
        <div class="row">
          <div class="text">
            <strong>{t('maint.backup.download')}</strong>
            <span class="muted small">{t('maint.backup.text')}</span>
          </div>
          <Button variant="primary" icon="arrow-down" disabled={backingUp} onclick={downloadBackup}>
            {t('maint.backup.button')}
          </Button>
        </div>

        <div class="col">
          <strong>{t('maint.restore.title')}</strong>
          <label
            class={['drop', dragging && 'over']}
            ondragover={(e) => {
              e.preventDefault();
              dragging = true;
            }}
            ondragleave={() => (dragging = false)}
            ondrop={onDrop}
          >
            <span class="drop-ico"><Icon name="backup" size={22} /></span>
            <span class="strong">
              {t('maint.restore.drop')} <span class="accent">{t('maint.restore.choose')}</span>
            </span>
            <span class="muted small">{t('maint.restore.text')}</span>
            <input
              class="file"
              type="file"
              accept=".tar.gz,.tgz,application/gzip"
              onchange={onPick}
              disabled={restorePhase.kind !== 'idle'}
            />
          </label>
          {#if restorePhase.kind === 'uploading'}
            <Meter value={pct(restorePhase)} label={t('maint.restore.uploading')} />
          {:else if restorePhase.kind === 'working'}
            <span class="muted small" aria-live="polite">{t('maint.restore.reading')}</span>
          {/if}
          {#if restoreError}<p class="error" role="alert">{restoreError}</p>{/if}
        </div>

        {#if lastBackup}
          <div class="saved">
            <span class="ok-ico"><Icon name="check" size={18} /></span>
            <div class="text">
              <strong>{t('maint.backup.saved')}</strong>
              <span class="mono muted tiny">{lastBackup.name} · {formatSize(lastBackup.size)}</span>
            </div>
          </div>
        {/if}

        <details>
          <summary>{t('maint.advanced')}</summary>
          <pre class="mono box">{t('maint.backup.advanced')}</pre>
        </details>
      </Card>
    </div>

    <div class="w6">
      <Card title={t('maint.fw.title')}>
        <div class="stats">
          <Stat
            label={t('maint.fw.installed')}
            value={board.data ? `${board.data.release.distribution} ${board.data.release.version}` : '…'}
            sub={info.data ? t('maint.fw.running', { uptime: duration(info.data.uptime) }) : undefined}
          />
          <Stat
            label={t('maint.fw.file')}
            value={fw ? formatSize(fw.size) : t('maint.fw.none')}
            sub={fw
              ? fwName || t(fw.source === 'asu' ? 'maint.fw.built' : 'maint.fw.uploaded')
              : t('maint.fw.noneSub')}
          />
        </div>

        {#if fwPhase.kind === 'uploading'}
          <Meter value={pct(fwPhase)} label={t('maint.fw.uploading')} />
          <span class="muted small" aria-live="polite">
            {t('maint.fw.progress', { sent: formatSize(fwPhase.sent), total: formatSize(fwPhase.total) })}
          </span>
        {:else if fwPhase.kind === 'working'}
          <span class="muted small" aria-live="polite">{t('maint.fw.checking')}</span>
        {:else if fwState(fw) === 'ok'}
          <div class="check good">
            <Badge tone="success">{t('maint.fw.ok')}</Badge>
            <span class="mono tiny">SHA-256 {fw?.sha256}</span>
          </div>
        {:else if fwState(fw) === 'bad'}
          <div class="check bad" role="alert">
            <Badge tone="danger">{t('maint.fw.bad')}</Badge>
            <ul>
              {#each check?.messages ?? [] as m, i (i)}<li class="small">{m}</li>{/each}
            </ul>
          </div>
        {:else if fwState(fw) === 'flashing'}
          <Badge tone="info">{t('maint.fw.flashing')}</Badge>
        {/if}
        {#if fwError}<p class="error" role="alert">{fwError}</p>{/if}

        <div class="toggle-row">
          <Toggle
            label={t('maint.fw.keep')}
            description={t(keep ? 'maint.fw.keepText' : 'maint.fw.wipeText')}
            bind:checked={keep}
          />
        </div>

        <div class="warn">
          <Icon name="alert" size={18} />
          <span>{t('maint.fw.warn')}</span>
        </div>

        <div class="actions">
          <label class="btn-file">
            <Icon name="arrow-up" size={18} />
            <span>{t('maint.fw.upload')}</span>
            <input class="file" type="file" onchange={onFirmware} disabled={fwPhase.kind !== 'idle'} />
          </label>
          <Button
            variant="primary"
            disabled={fwState(fw) !== 'ok' || flashing}
            onclick={() => (confirmFlash = true)}
          >
            {t('maint.fw.install')}
          </Button>
          {#if fw && fwState(fw) !== 'flashing'}
            <Button variant="ghost" onclick={cancelFirmware}>{t('maint.fw.discard')}</Button>
          {/if}
        </div>

        <details>
          <summary>{t('maint.advanced')}</summary>
          <pre class="mono box">{t('maint.fw.advanced', {
              target: board.data?.release.target ?? '',
              board: board.data?.board_name ?? '',
            })}</pre>
        </details>
      </Card>
    </div>

    <!-- backups (#255) -->
    <div>
      <AutoBackups />
    </div>

    <!-- firmware (#252): online upgrade keeping the installed packages -->
    <div>
      <OnlineUpgrade onChange={() => void status.reload()} onInstall={() => (confirmFlash = true)} />
    </div>

    <!-- lights (#400): nothing without a LED -->
    <LedsCard />

    <div class="w4">
      <Card title={t('maint.sched.title')}>
        <Toggle label={t('maint.sched.toggle')} description={t('maint.sched.text')} bind:checked={sEnabled} />
        <div class="pair">
          <Select
            label={t('maint.sched.day')}
            options={DAYS.map((d) => ({ value: d, label: t(`maint.day.${d}`) }))}
            bind:value={sDay}
            disabled={!sEnabled}
          />
          <Select label={t('maint.sched.time')} options={TIMES} bind:value={sTime} disabled={!sEnabled} />
        </div>
        {#if nextText}<span class="muted small">{nextText}</span>{/if}
        <div class="actions">
          <Button variant="primary" disabled={!schedDirty} onclick={saveSchedule}>{t('maint.save')}</Button>
        </div>
        <details>
          <summary>{t('maint.advanced')}</summary>
          <pre class="mono box">{`/etc/crontabs/root\n${cronLine}`}</pre>
        </details>
      </Card>
    </div>

    <div class="w4">
      <Card title={t('maint.restart.title')}>
        <div class="row">
          <div class="text">
            <strong>{t('maint.restart.router')}</strong>
            <span class="muted small">{t('maint.restart.routerText')}</span>
          </div>
          <Button icon="power" onclick={() => (confirmReboot = true)}>{t('maint.restart.reboot')}</Button>
        </div>
        <div class="row">
          <div class="text">
            <strong>{t('maint.restart.wifiOnly')}</strong>
            <span class="muted small">{t('maint.restart.wifiText')}</span>
          </div>
          <Button icon="refresh" onclick={restartWifi}>{t('maint.restart.wifiButton')}</Button>
        </div>
      </Card>
    </div>

    <div class="w4">
      <Card title={t('maint.reset.title')} class="danger-card">
        <div class="reset">
          <span class="danger-ico"><Icon name="alert" size={18} /></span>
          <span class="small">{t('maint.reset.text')}</span>
        </div>
        <div class="actions">
          <Button variant="danger" onclick={() => (confirmReset = true)}>{t('maint.reset.button')}</Button>
          <span class="muted tiny">{t('maint.reset.next')}</span>
        </div>
      </Card>
    </div>
  </div>
{/if}

<Modal
  open={confirmFlash}
  title={t('maint.fw.confirmTitle')}
  onClose={() => (confirmFlash = false)}
  busy={flashing}
>
  <p class="small">{t(keep ? 'maint.fw.confirmKeep' : 'maint.fw.confirmWipe')}</p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (confirmFlash = false)}>{t('maint.cancel')}</Button>
    <Button variant={keep ? 'primary' : 'danger'} disabled={flashing} onclick={flash}>
      {t('maint.fw.confirm')}
    </Button>
  {/snippet}
</Modal>

<Modal open={confirmReboot} title={t('maint.restart.confirmTitle')} onClose={() => (confirmReboot = false)}>
  <p class="small">{t('maint.restart.confirmText')}</p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (confirmReboot = false)}>{t('maint.cancel')}</Button>
    <Button variant="primary" icon="power" onclick={reboot}>{t('maint.restart.reboot')}</Button>
  {/snippet}
</Modal>

<Modal
  open={confirmReset}
  title={t('maint.reset.confirmTitle')}
  tone="danger"
  icon="alert"
  onClose={() => (confirmReset = false)}
>
  <form
    class="form"
    onsubmit={(e) => {
      e.preventDefault();
      void reset();
    }}
  >
    <p class="small">{t('maint.reset.confirmText')}</p>
    <TextField label={t('maint.reset.type', { word: WORD })} bind:value={typed} autocomplete="off" />
    <div class="actions end">
      <Button variant="ghost" type="button" onclick={() => (confirmReset = false)}>
        {t('maint.cancel')}
      </Button>
      <Button variant="danger" type="submit" disabled={typed.trim().toLowerCase() !== WORD.toLowerCase()}>
        {t('maint.reset.confirm')}
      </Button>
    </div>
  </form>
</Modal>

<style>
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
  }
  @container page (min-width: 1000px) {
    .w6 {
      grid-column: span 6;
    }
    .w4 {
      grid-column: span 4;
    }
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px 16px;
    padding: 4px 0 14px;
    border-bottom: 1px solid var(--border);
  }
  .row:last-child {
    border-bottom: 0;
    padding-bottom: 0;
  }
  .text {
    flex: 1 1 200px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .col {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .drop {
    position: relative;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 8px;
    padding: 22px 16px;
    border: 2px dashed var(--border-strong);
    border-radius: var(--radius-lg);
    background: var(--surface-sunken);
    text-align: center;
    cursor: pointer;
  }
  .drop.over,
  .drop:focus-within {
    border-color: var(--accent);
  }
  .drop-ico {
    width: 44px;
    height: 44px;
    border-radius: 99px;
    background: var(--surface);
    color: var(--accent-ink);
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .strong {
    font-weight: 600;
  }
  .accent {
    color: var(--accent);
  }
  .file {
    position: absolute;
    width: 1px;
    height: 1px;
    opacity: 0;
  }
  .saved {
    display: flex;
    gap: 12px;
    align-items: flex-start;
    padding: 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .ok-ico {
    color: var(--success);
    display: inline-flex;
  }
  .stats,
  .pair {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 10px;
  }
  .check {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 10px 12px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    overflow-wrap: anywhere;
  }
  .check ul {
    margin: 0;
    padding-left: 18px;
  }
  .check.bad {
    background: var(--danger-tint);
  }
  .toggle-row {
    padding: 4px 0;
    border-top: 1px solid var(--border);
    border-bottom: 1px solid var(--border);
  }
  .warn {
    display: flex;
    gap: 10px;
    align-items: flex-start;
    padding: 12px;
    background: var(--warning-tint);
    border-radius: var(--radius-md);
    font-size: 13px;
    line-height: 18px;
  }
  .warn :global(svg) {
    color: var(--warning);
    flex-shrink: 0;
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px;
  }
  .actions.end {
    justify-content: flex-end;
  }
  .btn-file {
    position: relative;
    display: inline-flex;
    align-items: center;
    gap: 8px;
    min-height: 44px;
    padding: 0 16px;
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    background: var(--surface);
    color: var(--ink);
    font-weight: 600;
    font-size: 14px;
    cursor: pointer;
  }
  .btn-file:focus-within {
    outline: 2px solid var(--accent);
    outline-offset: 2px;
  }
  .reset {
    display: flex;
    gap: 12px;
    align-items: flex-start;
  }
  .danger-ico {
    width: 36px;
    height: 36px;
    flex-shrink: 0;
    border-radius: var(--radius-md);
    background: var(--danger-tint);
    color: var(--danger);
    display: flex;
    align-items: center;
    justify-content: center;
  }
  :global(.danger-card) {
    border-color: var(--danger) !important;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 13px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  p {
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .mono {
    font-family: var(--font-mono);
  }
  details summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
  .box {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
  .form {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
</style>
