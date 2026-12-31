<!--
  @component
  Settings › Accounts (#257): the router's sign-in accounts (`orbo.accounts`), the rpcd `login` sections that
  LuCI uses too, so each one signs in to both with the same rights. Admin = change everything; read-only =
  look at everything, change nothing (rpcd refuses the writes; Orbo greys them out). root is listed but
  never changed here (its password is the card above). Accounts made by hand keep their lists until a role
  is picked. Removing an account or changing its role signs it out everywhere.
-->
<script lang="ts">
  import { backend, type Account, type ApiError } from '$api';
  import { t } from '$i18n';
  import { access, can } from '$lib/access.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { strength, MIN_LENGTH } from '../setup/admin/strength';
  import { removeBlock, roleBlock, sorted, usernameIssue, type EditableRole } from './accounts';

  const list = resource(() => backend.accounts.list());
  const accounts = $derived(sorted(list.data ?? []));
  const manage = $derived(can('orbo.accounts', 'add'));
  const me = $derived(access.username);

  const roleOptions = $derived([
    { value: 'admin' as EditableRole, label: t('settings.acc.role.admin') },
    { value: 'readonly' as EditableRole, label: t('settings.acc.role.readonly') },
    { value: 'family' as EditableRole, label: t('settings.acc.role.family') }, // family (#263)
  ]);

  /* ── add / edit ────────────────────────────────────────────────────── */

  /** null: closed; `{}`: add; `{ account }`: edit. */
  let dialog = $state<{ account?: Account } | null>(null);
  let username = $state('');
  let role = $state<EditableRole>('readonly');
  let pw = $state('');
  let pw2 = $state('');
  let busy = $state(false);
  let formError = $state<string | null>(null);
  let fieldErrors = $state<Record<string, string>>({});

  function openAdd() {
    dialog = {};
    username = '';
    role = 'readonly';
    pw = pw2 = '';
    formError = null;
    fieldErrors = {};
  }

  function openEdit(a: Account) {
    dialog = { account: a };
    username = a.username;
    role = a.role === 'custom' ? 'readonly' : a.role;
    pw = pw2 = '';
    formError = null;
    fieldErrors = {};
  }

  const editing = $derived(dialog?.account);
  const nameIssue = $derived(
    dialog && !editing && username ? usernameIssue(username, list.data ?? []) : null,
  );
  const pwIssue = $derived(
    !pw
      ? null
      : [...pw].length < MIN_LENGTH
        ? t('settings.pw.short', { min: MIN_LENGTH })
        : pw2 && pw2 !== pw
          ? t('settings.pw.mismatch')
          : null,
  );
  const block = $derived(editing ? roleBlock(editing, role, list.data ?? [], me) : null);
  const roleChanged = $derived(!!editing && (editing.role === 'custom' || role !== editing.role));
  const canSave = $derived(
    !busy &&
      !pwIssue &&
      pw === pw2 &&
      (editing ? !block && (roleChanged || !!pw) : !!username && !nameIssue && !!pw),
  );

  function errorText(e: ApiError): string {
    const f = e.fields ?? {};
    if (f.password) return t(`settings.pw.error.${f.password}`, { min: MIN_LENGTH });
    if (f.username) return t(`settings.acc.error.${f.username}`);
    if (f.role)
      return t(f.role === 'last-admin' ? 'settings.acc.error.last-admin' : 'settings.acc.error.role');
    return describeError(e).reason;
  }

  async function save() {
    if (!canSave || !dialog) return;
    busy = true;
    const r = editing
      ? await backend.accounts.update(editing.username, {
          ...(roleChanged ? { role } : {}),
          ...(pw ? { password: pw } : {}),
        })
      : await backend.accounts.add({ username, password: pw, role });
    busy = false;
    if (r.ok) {
      list.data = r.data;
      toast({
        tone: 'success',
        title: t(editing ? 'settings.acc.saved' : 'settings.acc.added', { user: username }),
      });
      dialog = null;
      pw = pw2 = '';
    } else {
      fieldErrors = r.error.fields ?? {};
      formError = errorText(r.error);
    }
  }

  /* ── remove ────────────────────────────────────────────────────────── */

  let removing = $state<Account | null>(null);
  let removeBusy = $state(false);
  async function remove() {
    if (!removing) return;
    removeBusy = true;
    const name = removing.username;
    const r = await backend.accounts.remove(name);
    removeBusy = false;
    if (r.ok) {
      list.data = r.data;
      removing = null;
      toast({ tone: 'success', title: t('settings.acc.removed', { user: name }) });
    } else {
      removing = null;
      toast({ tone: 'danger', title: t('settings.acc.removeFailed'), body: errorText(r.error) });
    }
  }

  /* ── two-step sign-in (#395): off for somebody who lost their phone and codes ── */

  let resetting = $state<Account | null>(null);
  let resetBusy = $state(false);
  async function reset() {
    if (!resetting) return;
    resetBusy = true;
    const name = resetting.username;
    const r = await backend.twostep.reset(name);
    resetBusy = false;
    resetting = null;
    if (r.ok) toast({ tone: 'success', title: t('twostep.resetDone', { user: name }) });
    else toast({ tone: 'danger', title: t('twostep.failed'), body: describeError(r.error).reason });
    void list.reload();
  }

  const roleTone = (a: Account) =>
    a.role === 'admin' ? 'info' : a.role === 'readonly' ? 'neutral' : 'warning';
</script>

<Card title={t('settings.acc.title')}>
  {#snippet action()}
    {#if manage}
      <Button size="sm" icon="plus" onclick={openAdd} data-testid="account-add">
        {t('settings.acc.add')}
      </Button>
    {/if}
  {/snippet}
  <p class="muted small intro">{t('settings.acc.intro')}</p>
  {#if list.error && !list.data}
    <ErrorBanner
      error={list.error}
      what={t('settings.acc.what')}
      onRetry={list.reload}
      retrying={list.refreshing}
    />
  {/if}
  <ul class="accounts" aria-label={t('settings.acc.title')}>
    {#each accounts as a (a.username)}
      <li class="account" data-account={a.username}>
        <Icon name="user" size={18} />
        <div class="who">
          <span class="name">
            <strong class="mono">{a.username}</strong>
            <Badge tone={roleTone(a)} dot={false}>{t(`settings.acc.role.${a.role}`)}</Badge>
            {#if a.username === me}<Badge tone="success" dot={false}>{t('settings.acc.you')}</Badge>{/if}
            {#if a.twostep}<Badge tone="success" dot={false}>{t('twostep.badge')}</Badge>{/if}
            {#if a.password === 'none'}<Badge tone="danger">{t('settings.acc.noPassword')}</Badge>{/if}
          </span>
          <span class="muted small">
            {#if a.root}{t('settings.acc.rootText')}
            {:else if a.role === 'custom'}{t('settings.acc.customText', {
                read: a.read.join(' ') || '–',
                write: a.write.join(' ') || '–',
              })}
            {:else}{t(`settings.acc.roleText.${a.role}`)}{/if}
          </span>
        </div>
        {#if a.twostep && a.username !== me && can('orbo.twostep', 'reset')}
          <Button size="sm" variant="ghost" onclick={() => (resetting = a)}>{t('twostep.reset')}</Button>
        {/if}
        {#if manage && !a.root}
          <div class="row-actions">
            <Button size="sm" variant="ghost" onclick={() => openEdit(a)}>{t('settings.acc.edit')}</Button>
            <Button
              size="sm"
              variant="danger-quiet"
              disabled={!!removeBlock(a, list.data ?? [], me)}
              title={removeBlock(a, list.data ?? [], me)
                ? t(`settings.acc.block.${removeBlock(a, list.data ?? [], me)}`)
                : undefined}
              onclick={() => (removing = a)}
            >
              {t('settings.acc.remove')}
            </Button>
          </div>
        {/if}
      </li>
    {/each}
  </ul>
  <p class="note muted small"><Icon name="info" size={16} /><span>{t('settings.acc.luci')}</span></p>
</Card>

<Modal
  open={dialog !== null}
  title={editing ? t('settings.acc.editTitle', { user: editing.username }) : t('settings.acc.addTitle')}
  onClose={() => (dialog = null)}
  {busy}
>
  <form
    class="form"
    onsubmit={(e) => {
      e.preventDefault();
      void save();
    }}
  >
    {#if !editing}
      <TextField
        label={t('settings.acc.username')}
        bind:value={username}
        mono
        autocomplete="off"
        autocapitalize="off"
        spellcheck="false"
        hint={t('settings.acc.usernameHint')}
        error={nameIssue
          ? t(`settings.acc.error.${nameIssue}`)
          : fieldErrors.username
            ? t(`settings.acc.error.${fieldErrors.username}`)
            : undefined}
      />
    {/if}
    <div class="field">
      <span class="label">{t('settings.acc.role')}</span>
      <Segmented label={t('settings.acc.role')} options={roleOptions} bind:value={role} />
      <span class="muted small">{t(`settings.acc.roleText.${role}`)}</span>
      {#if editing?.role === 'custom'}
        <span class="muted small">{t('settings.acc.customReplace')}</span>
      {/if}
      {#if block}<span class="error small" role="alert">{t(`settings.acc.block.${block}`)}</span>{/if}
    </div>
    <TextField
      label={editing ? t('settings.acc.newPassword') : t('settings.pw.new')}
      type="password"
      autocomplete="new-password"
      bind:value={pw}
      hint={editing ? t('settings.acc.keepPassword') : undefined}
      strength={pw ? strength(pw) : undefined}
    />
    <TextField
      label={t('settings.pw.confirm')}
      type="password"
      autocomplete="new-password"
      bind:value={pw2}
      error={pwIssue ?? undefined}
    />
    {#if formError}<p class="error small" role="alert">{formError}</p>{/if}
    <div class="actions">
      <Button variant="ghost" type="button" onclick={() => (dialog = null)}>{t('settings.cancel')}</Button>
      <Button variant="primary" type="submit" disabled={!canSave}>
        {editing ? t('settings.acc.save') : t('settings.acc.create')}
      </Button>
    </div>
  </form>
</Modal>

<Modal
  open={removing !== null}
  title={t('settings.acc.removeTitle', { user: removing?.username ?? '' })}
  description={t('settings.acc.removeText')}
  tone="danger"
  onClose={() => (removing = null)}
  busy={removeBusy}
>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (removing = null)}>{t('settings.cancel')}</Button>
    <Button variant="danger" disabled={removeBusy} onclick={() => void remove()}>
      {t('settings.acc.remove')}
    </Button>
  {/snippet}
</Modal>

<Modal
  open={resetting !== null}
  title={t('twostep.resetTitle', { user: resetting?.username ?? '' })}
  description={t('twostep.resetText')}
  tone="danger"
  onClose={() => (resetting = null)}
  busy={resetBusy}
>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (resetting = null)}>{t('settings.cancel')}</Button>
    <Button variant="danger" disabled={resetBusy} onclick={() => void reset()}>{t('twostep.off')}</Button>
  {/snippet}
</Modal>

<style>
  .intro {
    margin: 0 0 8px;
  }
  .accounts {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .account {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 10px 0;
    border-bottom: 1px solid var(--border);
  }
  .account > :global(svg) {
    flex-shrink: 0;
    color: var(--ink-muted);
  }
  .who {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .name {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .row-actions {
    display: flex;
    gap: 4px;
  }
  .note {
    display: flex;
    gap: 8px;
    align-items: flex-start;
    margin: 10px 0 0;
  }
  .note :global(svg) {
    flex-shrink: 0;
    margin-top: 2px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .error {
    color: var(--danger);
    margin: 0;
  }
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .label {
    font-size: 13px;
    font-weight: 600;
  }
  .actions {
    display: flex;
    justify-content: flex-end;
    gap: 8px;
  }
</style>
