<!--
  @component
  Automatic backups (#255): when copies are taken (daily or weekly, and before every change applied
  through safe apply), where they are kept (a USB drive when one is plugged in, else a size-capped
  history on flash), an optional copy on a server of the user's (WebDAV, SMB or SFTP, encrypted with
  a passphrase if asked), and the history: download, compare with the current settings, restore
  (staged through safe apply like an uploaded backup) and delete. Everything goes through
  `orbo.backup`.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import {
    backend,
    type BackupCompare,
    type BackupEntry,
    type BackupRemoteType,
    type BackupSchedule,
    type BackupSettings,
    type FeatureId,
  } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { route } from '$lib/router.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { fromBase64, saveFile } from './upload';

  const status = resource(() => backend.backups.status());
  const st = $derived(status.data);

  // While a remote copy is being sent, look again every few seconds.
  $effect(() => {
    if (!st?.remote_last?.running) return;
    const id = setTimeout(() => void status.reload(), 3000);
    return () => clearTimeout(id);
  });
  $effect(() => {
    void features.ensure();
  });

  /* ── settings form ─────────────────────────────────────────────────── */

  type Day = BackupSettings['day'];
  let schedule = $state<BackupSchedule>('weekly');
  let day = $state<Day>('sun');
  let time = $state('03:30');
  let beforeApply = $state(true);
  let usb = $state(true);
  let localMax = $state('256');
  let remoteType = $state<BackupRemoteType>('none');
  let url = $state('');
  let user = $state('');
  let password = $state('');
  let keep = $state('10');
  let encrypt = $state(false);
  let passphrase = $state('');
  let fieldErrors = $state<Record<string, string>>({});
  let saving = $state(false);

  let formKey = '';
  $effect(() => {
    const s = st?.settings;
    if (!s) return;
    const k = JSON.stringify(s);
    if (k === formKey) return;
    formKey = k;
    schedule = s.schedule;
    day = s.day;
    time = s.time;
    beforeApply = s.before_apply;
    usb = s.usb;
    localMax = String(s.local_max);
    remoteType = s.remote.type;
    url = s.remote.url;
    user = s.remote.user;
    keep = String(s.remote.keep);
    encrypt = s.remote.encrypt;
    password = '';
    passphrase = '';
  });

  const dirty = $derived.by(() => {
    const s = st?.settings;
    if (!s) return false;
    return (
      s.schedule !== schedule ||
      s.day !== day ||
      s.time !== time ||
      s.before_apply !== beforeApply ||
      s.usb !== usb ||
      String(s.local_max) !== localMax ||
      s.remote.type !== remoteType ||
      (remoteType !== 'none' &&
        (s.remote.url !== url ||
          s.remote.user !== user ||
          String(s.remote.keep) !== keep ||
          s.remote.encrypt !== encrypt ||
          password !== '' ||
          passphrase !== ''))
    );
  });

  const DAYS: Day[] = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
  const TIMES = Array.from(
    { length: 48 },
    (_, i) => `${String(Math.floor(i / 2)).padStart(2, '0')}:${i % 2 ? '30' : '00'}`,
  );
  const SIZES = ['64', '128', '256', '512', '1024'];
  const REMOTES: BackupRemoteType[] = ['none', 'webdav', 'smb', 'sftp'];
  const timeOptions = $derived(TIMES.includes(time) ? TIMES : [...TIMES, time].sort());

  /** The optional package the chosen remote needs, when it is missing. */
  const remoteFeature = $derived<FeatureId | null>(
    remoteType === 'smb' && !st?.tools.cifs
      ? 'backup-smb'
      : remoteType === 'sftp' && !st?.tools.sftp
        ? 'backup-sftp'
        : null,
  );
  const cryptMissing = $derived(remoteType !== 'none' && encrypt && !st?.tools.ccrypt);

  const fieldText = (k: string) => (fieldErrors[k] ? t(`backup.err.${fieldErrors[k]}`) : undefined);

  async function save() {
    fieldErrors = {};
    saving = true;
    const r = await backend.backups.configure({
      schedule,
      day,
      time,
      before_apply: beforeApply,
      usb,
      local_max: Number(localMax),
      remote: {
        type: remoteType,
        url: url.trim(),
        user: user.trim(),
        keep: Number(keep) || 10,
        encrypt,
        ...(password ? { password } : {}),
        ...(passphrase ? { passphrase } : {}),
      },
    });
    saving = false;
    if (!r.ok) {
      fieldErrors = r.error.fields ?? {};
      toast({ tone: 'danger', title: t('backup.saveFailed'), body: describeError(r.error).reason });
      return;
    }
    formKey = '';
    status.data = r.data;
    toast({ tone: 'success', title: t('backup.saved') });
  }

  /* ── back up now ───────────────────────────────────────────────────── */

  let taking = $state(false);
  async function takeNow() {
    taking = true;
    const r = await backend.backups.take();
    taking = false;
    if (!r.ok) {
      const body = r.error.fields?.space === 'no-space' ? t('backup.noSpace') : describeError(r.error).reason;
      return toast({ tone: 'danger', title: t('backup.takeFailed'), body });
    }
    status.data = r.data.status;
    toast({
      tone: 'success',
      title: t(r.data.skipped ? 'backup.unchanged' : 'backup.taken'),
      ...(r.data.status.settings.remote.type !== 'none' ? { body: t('backup.sending') } : {}),
    });
  }

  /* ── history ───────────────────────────────────────────────────────── */

  const when = (s: number) =>
    new Date(s * 1000).toLocaleString([], {
      weekday: 'short',
      day: 'numeric',
      month: 'short',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    });

  const reasonText = (e: BackupEntry) =>
    e.reason === 'apply'
      ? e.label
        ? t('backup.reason.applyLabel', { label: e.label })
        : t('backup.reason.apply')
      : t(`backup.reason.${e.reason}`);

  async function download(e: BackupEntry) {
    const r = await backend.backups.download(e.id);
    if (!r.ok)
      return toast({
        tone: 'danger',
        title: t('backup.downloadFailed'),
        body: describeError(r.error).reason,
      });
    saveFile(r.data.name, fromBase64(r.data.data));
  }

  let comparing = $state<BackupEntry | null>(null);
  let cmp = $state<BackupCompare | null>(null);
  let cmpError = $state<string | null>(null);
  async function compare(e: BackupEntry) {
    comparing = e;
    cmp = null;
    cmpError = null;
    const r = await backend.backups.compare(e.id);
    if (comparing?.id !== e.id) return;
    if (r.ok) cmp = r.data;
    else cmpError = describeError(r.error).reason;
  }
  // change history (#399): `#/maintenance?compare=<id>` opens the comparison with that copy.
  let asked = '';
  $effect(() => {
    const id = route.query.get('compare') ?? '';
    const e = st?.backups.find((b) => b.id === id);
    if (!e || asked === id) return;
    asked = id;
    untrack(() => void compare(e));
  });
  const show = (v: string | string[] | undefined) => (Array.isArray(v) ? v.join(', ') : (v ?? ''));
  const cmpCount = $derived(cmp ? cmp.configs.reduce((n, c) => n + Math.max(1, c.changes.length), 0) : 0);

  let restoring = $state<BackupEntry | null>(null);
  let restoreBusy = $state(false);
  async function restore() {
    const e = restoring;
    if (!e) return;
    restoreBusy = true;
    const r = await backend.backups.restore(e.id);
    restoreBusy = false;
    restoring = null;
    if (!r.ok) {
      return toast({
        tone: 'danger',
        title: t('backup.restoreFailed'),
        body: r.error.kind === 'conflict' ? t('apply.conflict.stage') : describeError(r.error).reason,
      });
    }
    // Staged outside the apply store: let the pending banner pick it up.
    void apply.refresh();
    toast({
      tone: 'info',
      title: t('maint.restore.staged', { count: r.data.configs.length }),
      body: t('maint.restore.stagedBody'),
    });
  }

  let removing = $state<BackupEntry | null>(null);
  async function remove() {
    const e = removing;
    if (!e) return;
    const r = await backend.backups.remove(e.id);
    removing = null;
    if (!r.ok)
      return toast({ tone: 'danger', title: t('backup.removeFailed'), body: describeError(r.error).reason });
    status.data = r.data;
  }

  const usedPct = $derived.by(() => {
    if (!st) return 0;
    const sp = st.where === 'usb' && st.usb ? st.usb : st.flash;
    return sp.max ? Math.min(100, Math.round((sp.used / sp.max) * 100)) : 0;
  });
  const nextText = $derived(st?.next ? t('backup.next', { when: when(st.next) }) : t('backup.noSchedule'));
  const remoteText = $derived.by(() => {
    const r = st?.remote_last;
    if (!r || st?.settings.remote.type === 'none') return null;
    if (r.running) return t('backup.remote.running');
    if (r.time === undefined) return null;
    return r.ok
      ? t('backup.remote.ok', { when: when(r.time) })
      : t('backup.remote.failed', { when: when(r.time), error: r.error ?? '' });
  });
</script>

<Card title={t('backup.title')}>
  {#snippet action()}
    <Button variant="primary" icon="backup" disabled={taking || !st} onclick={takeNow}>
      {t('backup.now')}
    </Button>
  {/snippet}

  {#if status.status === 'loading' && !st}
    <LoadingSkeleton shape="list" count={3} what={t('backup.what')} />
  {:else if !st}
    {#if status.error}
      <ErrorBanner
        error={status.error}
        what={t('backup.what')}
        onRetry={status.reload}
        retrying={status.refreshing}
      />
    {/if}
  {:else}
    <div class="layout">
      <section class="settings" aria-labelledby="bk-settings">
        <h3 id="bk-settings" class="sub">{t('backup.when')}</h3>
        <div class="pair">
          <Select
            label={t('backup.schedule')}
            options={(['off', 'daily', 'weekly'] as const).map((v) => ({
              value: v,
              label: t(`backup.schedule.${v}`),
            }))}
            bind:value={schedule}
          />
          {#if schedule === 'weekly'}
            <Select
              label={t('maint.sched.day')}
              options={DAYS.map((d) => ({ value: d, label: t(`maint.day.${d}`) }))}
              bind:value={day}
            />
          {/if}
          {#if schedule !== 'off'}
            <Select
              label={t('maint.sched.time')}
              options={timeOptions}
              bind:value={time}
              error={fieldText('time')}
            />
          {/if}
        </div>
        <Toggle
          label={t('backup.beforeApply')}
          description={t('backup.beforeApplyText')}
          bind:checked={beforeApply}
        />

        <h3 class="sub">{t('backup.where')}</h3>
        <Toggle label={t('backup.usb')} description={t('backup.usbText')} bind:checked={usb} />
        <Select
          label={t('backup.localMax')}
          options={SIZES.map((v) => ({ value: v, label: formatSize(Number(v) * 1024) }))}
          bind:value={localMax}
          hint={st.flash.free !== null
            ? t('backup.flashFree', { free: formatSize(st.flash.free) })
            : undefined}
        />

        <h3 class="sub">{t('backup.remote')}</h3>
        <Select
          label={t('backup.remote.type')}
          options={REMOTES.map((v) => ({ value: v, label: t(`backup.remote.${v}`) }))}
          bind:value={remoteType}
        />
        {#if remoteType !== 'none'}
          {#if remoteFeature}
            <InstallCard feature={remoteFeature} learnMore={null} />
          {/if}
          <TextField
            label={t('backup.remote.url')}
            hint={t(`backup.remote.urlHint.${remoteType}`)}
            bind:value={url}
            mono
            autocomplete="off"
            spellcheck={false}
            error={fieldText('remote.url')}
          />
          <div class="pair">
            <TextField
              label={t('backup.remote.user')}
              bind:value={user}
              autocomplete="off"
              error={fieldText('remote.user')}
            />
            {#if remoteType !== 'sftp'}
              <TextField
                label={t('backup.remote.password')}
                type="password"
                bind:value={password}
                autocomplete="new-password"
                placeholder={st.settings.remote.password_set ? t('backup.keepSaved') : ''}
                error={fieldText('remote.password')}
              />
            {/if}
          </div>
          {#if remoteType === 'sftp' && st.sftp_key}
            <div class="col">
              <strong class="small">{t('backup.sftpKey')}</strong>
              <pre class="mono box">{st.sftp_key}</pre>
            </div>
          {:else if remoteType === 'sftp' && !remoteFeature}
            <span class="muted small">{t('backup.sftpKeyLater')}</span>
          {/if}
          <Select
            label={t('backup.remote.keep')}
            options={['3', '5', '10', '20', '50'].map((v) => ({ value: v, label: v }))}
            bind:value={keep}
          />
          <Toggle label={t('backup.encrypt')} description={t('backup.encryptText')} bind:checked={encrypt} />
          {#if encrypt}
            {#if cryptMissing}
              <InstallCard feature="backup-crypt" learnMore={null} />
            {/if}
            <TextField
              label={t('backup.passphrase')}
              type="password"
              bind:value={passphrase}
              autocomplete="new-password"
              placeholder={st.settings.remote.passphrase_set ? t('backup.keepSaved') : ''}
              hint={t('backup.passphraseHint')}
              error={fieldText('remote.passphrase')}
            />
          {/if}
          {#if remoteText}
            <span
              class={['small', st.remote_last?.ok === false && !st.remote_last.running ? 'error' : 'muted']}
              aria-live="polite"
            >
              {remoteText}
            </span>
          {/if}
        {/if}
        <div class="actions">
          <Button variant="primary" disabled={!dirty || saving} onclick={save}>{t('maint.save')}</Button>
        </div>
      </section>

      <section class="history" aria-labelledby="bk-history">
        <h3 id="bk-history" class="sub">{t('backup.history')}</h3>
        <div class="summary">
          <span class="small">
            {st.where === 'usb' && st.usb
              ? t('backup.onUsb', { mount: st.usb.mount })
              : t('backup.onFlash', { used: formatSize(st.flash.used), max: formatSize(st.flash.max) })}
          </span>
          {#if st.where === 'flash'}
            <Meter value={usedPct} label={t('backup.used')} />
          {/if}
          <span class="muted small">{nextText}</span>
          {#if st.last && !st.last.ok}
            <span class="error small" role="alert">
              {t('backup.lastFailed', { when: when(st.last.time), error: st.last.error ?? '' })}
            </span>
          {/if}
        </div>

        {#if !st.backups.length}
          <p class="muted small">{t('backup.empty')}</p>
        {:else}
          <ul class="list" aria-label={t('backup.history')}>
            {#each st.backups as e (e.id)}
              <li class="item">
                <div class="text">
                  <strong class="small">{when(e.time)}</strong>
                  <span class="muted tiny">
                    {reasonText(e)} · {formatSize(e.size)}
                  </span>
                </div>
                <Badge tone={e.where === 'usb' ? 'info' : 'neutral'}>{t(`backup.where.${e.where}`)}</Badge>
                <div class="row-actions">
                  <Button size="sm" variant="ghost" onclick={() => compare(e)}>{t('backup.compare')}</Button>
                  <Button size="sm" variant="ghost" icon="arrow-down" onclick={() => download(e)}>
                    {t('backup.download')}
                  </Button>
                  <Button size="sm" variant="secondary" onclick={() => (restoring = e)}>
                    {t('backup.restore')}
                  </Button>
                  <Button size="sm" variant="danger-quiet" onclick={() => (removing = e)}>
                    {t('backup.delete')}
                  </Button>
                </div>
              </li>
            {/each}
          </ul>
        {/if}
      </section>
    </div>
  {/if}
</Card>

<Modal
  open={!!comparing}
  title={t('backup.compareTitle', { when: comparing ? when(comparing.time) : '' })}
  description={t('backup.compareText')}
  width={720}
  onClose={() => (comparing = null)}
>
  {#if cmpError}
    <p class="error small" role="alert">{cmpError}</p>
  {:else if !cmp}
    <span class="muted small" aria-live="polite">{t('backup.comparing')}</span>
  {:else if !cmp.configs.length}
    <p class="small">{t('backup.same')}</p>
  {:else}
    <p class="small">{t('backup.changes', { count: cmpCount })}</p>
    {#each cmp.configs as c (c.config)}
      <section class="cfg">
        <h4 class="mono small">
          /etc/config/{c.config}
          {#if c.change !== 'changed'}<Badge tone={c.change === 'added' ? 'success' : 'warning'}>
              {t(`backup.change.${c.change}`)}
            </Badge>{/if}
        </h4>
        <ul class="changes">
          {#each c.changes as ch, i (i)}
            <li class="mono tiny">
              {#if ch.option === undefined}
                <span class={ch.change}>{ch.change === 'added' ? '+' : '−'} {ch.section} ({ch.type})</span>
              {:else if ch.change === 'changed'}
                <span>
                  {ch.section}.{ch.option}: <del>{show(ch.before)}</del> → <ins>{show(ch.after)}</ins>
                </span>
              {:else if ch.change === 'added'}
                <span class="added">+ {ch.section}.{ch.option} = {show(ch.after)}</span>
              {:else}
                <span class="removed">− {ch.section}.{ch.option} = {show(ch.before)}</span>
              {/if}
            </li>
          {/each}
        </ul>
      </section>
    {/each}
    {#if cmp.truncated}<p class="muted small">{t('backup.truncated')}</p>{/if}
  {/if}
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (comparing = null)}>{t('maint.cancel')}</Button>
    {#if comparing && cmp?.configs.length}
      <Button
        variant="primary"
        onclick={() => {
          restoring = comparing;
          comparing = null;
        }}
      >
        {t('backup.restore')}
      </Button>
    {/if}
  {/snippet}
</Modal>

<Modal
  open={!!restoring}
  title={t('backup.restoreTitle')}
  busy={restoreBusy}
  onClose={() => (restoring = null)}
>
  <p class="small">{t('backup.restoreText', { when: restoring ? when(restoring.time) : '' })}</p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (restoring = null)}>{t('maint.cancel')}</Button>
    <Button variant="primary" disabled={restoreBusy} onclick={restore}>{t('backup.restoreConfirm')}</Button>
  {/snippet}
</Modal>

<Modal open={!!removing} title={t('backup.deleteTitle')} tone="danger" onClose={() => (removing = null)}>
  <p class="small">{t('backup.deleteText', { when: removing ? when(removing.time) : '' })}</p>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (removing = null)}>{t('maint.cancel')}</Button>
    <Button variant="danger" onclick={remove}>{t('backup.delete')}</Button>
  {/snippet}
</Modal>

<style>
  .layout {
    display: grid;
    grid-template-columns: minmax(0, 1fr);
    gap: 20px;
  }
  @media (min-width: 980px) {
    .layout {
      grid-template-columns: minmax(0, 5fr) minmax(0, 7fr);
    }
  }
  .settings,
  .history,
  .col,
  .summary {
    display: flex;
    flex-direction: column;
    gap: 10px;
    min-width: 0;
  }
  .sub {
    margin: 6px 0 0;
    font-size: 14px;
    font-weight: 600;
  }
  .pair {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(140px, 1fr));
    gap: 10px;
  }
  .actions {
    display: flex;
    gap: 10px;
  }
  .list {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .item {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
    padding: 10px 0;
    border-top: 1px solid var(--border);
  }
  .text {
    flex: 1 1 180px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .row-actions {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
  }
  .cfg h4 {
    margin: 12px 0 4px;
    display: flex;
    gap: 8px;
    align-items: center;
  }
  .changes {
    margin: 0;
    padding: 0;
    list-style: none;
    display: flex;
    flex-direction: column;
    gap: 2px;
    overflow-wrap: anywhere;
  }
  .added,
  ins {
    color: var(--success);
    text-decoration: none;
  }
  .removed,
  del {
    color: var(--danger);
  }
  .box {
    margin: 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .error {
    color: var(--danger);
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
</style>
