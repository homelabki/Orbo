<!--
  Step 2, admin password (#23, board W2): the root password (Orbo, LuCI and SSH) with a strength meter, and
  SSH access with public keys, optionally keys only. Next unlocks at "Fair"; an empty password keeps the
  current one when the router has one. The password is held in the draft only once it is complete (strong
  enough and typed twice), and reaches the router through rpcd at the review step; it is never logged.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { backend, type WizardAdmin, type WizardPlan } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import type { StepProps } from '../steps';
  import { adminIssues, issueMessage } from '../admin/check';
  import { keyLines, parseKey, type KeyCheck } from '../admin/sshkey';
  import { MIN_LENGTH, MIN_STRENGTH, strength } from '../admin/strength';

  let { draft, onChange, onValid, registerNext }: StepProps<WizardAdmin> = $props();

  // The draft only seeds the fields; from then on the fields are the truth and every edit is saved.
  // svelte-ignore state_referenced_locally
  const initial = draft;
  let password = $state(initial?.password ?? '');
  let confirm = $state(initial?.password ?? '');
  let keysText = $state(initial?.ssh.keys.join('\n') ?? '');
  let keyOnly = $state(initial?.ssh.key_only ?? false);
  let show = $state(false);
  let confirmLeft = $state(false);
  let keyOnlyRefused = $state(false);
  /** Router side: whether root has a password (an empty field keeps it), and the plan to validate against. */
  let passwordSet: boolean | undefined = $state();
  let base: WizardPlan | null = null;
  let ready = $state(initial !== undefined);
  let touched = false;
  let server: { password?: string; keys?: string } = $state({});
  let keysBox: HTMLTextAreaElement | undefined = $state();

  const uid = $props.id();
  const level = $derived(strength(password));
  const lines = $derived(keyLines(keysText));
  const checks: KeyCheck[] = $derived(lines.map(parseKey));
  const hasValidKey = $derived(checks.some((c) => c.ok));
  const keysOk = $derived(checks.every((c) => c.ok) && (!keyOnly || hasValidKey));
  const mismatch = $derived(
    confirm !== '' && confirm !== password && (confirmLeft || confirm.length >= password.length),
  );
  const passwordOk = $derived(
    password === '' ? confirm === '' && passwordSet === true : level >= MIN_STRENGTH && confirm === password,
  );
  const value: WizardAdmin = $derived({
    ...(password !== '' && passwordOk ? { password } : {}),
    ssh: { key_only: keyOnly, keys: lines },
  });

  onMount(() => {
    void backend.wizard.status().then((r) => (passwordSet = r.ok ? r.data.password_set : false));
    void backend.wizard.defaults().then((r) => {
      if (r.ok) {
        base = r.data;
        // Start from the router's SSH settings, unless the user got there first.
        if (!ready && !touched) {
          keysText = r.data.admin.ssh.keys.join('\n');
          keyOnly = r.data.admin.ssh.key_only;
        }
      }
      ready = true;
    });
    registerNext(next);
    return () => registerNext(null);
  });

  $effect(() => {
    // untrack: saving the draft reads all of it (JSON), which must not make this effect depend on it.
    const v = $state.snapshot(value) as WizardAdmin;
    if (ready) untrack(() => onChange(v));
  });
  $effect(() => {
    const ok = ready && passwordSet !== undefined && passwordOk && keysOk;
    untrack(() => onValid(ok));
  });

  async function next(): Promise<boolean> {
    const issues = await adminIssues(base, $state.snapshot(value) as WizardAdmin);
    if (!issues?.length) return true;
    const found: typeof server = {};
    for (const i of issues) {
      const m = /^admin\.ssh\.keys\.(\d+)$/.exec(i.field);
      if (m) found.keys ??= t('setup.admin.key.line', { n: Number(m[1]) + 1, error: issueMessage(i) });
      else if (i.field.startsWith('admin.ssh')) found.keys ??= issueMessage(i);
      else found.password ??= issueMessage(i);
    }
    server = found;
    await tick();
    document.getElementById(found.password ? `${uid}-pw` : `${uid}-keys`)?.focus();
    return false;
  }

  function onKeyOnly(e: Event & { currentTarget: HTMLInputElement }) {
    touched = true;
    if (e.currentTarget.checked && !hasValidKey) {
      e.currentTarget.checked = false;
      keyOnly = false;
      keyOnlyRefused = true;
      return;
    }
    keyOnlyRefused = false;
  }

  async function addKey() {
    if (keysText !== '' && !keysText.endsWith('\n')) keysText += '\n';
    await tick();
    keysBox?.focus();
    keysBox?.setSelectionRange(keysText.length, keysText.length);
  }

  const short = (fp: string) => (fp.length > 20 ? `${fp.slice(0, 11)}…${fp.slice(-4)}` : fp);
  const [hintBefore, hintAfter] = t('setup.admin.keys.hint').split('{file}');
  const [tipBefore, tipAfter] = t('setup.admin.tip.body').split('{example}');

  const keysError = $derived.by(() => {
    if (server.keys) return server.keys;
    const bad = checks.findIndex((c) => !c.ok);
    if (bad >= 0) {
      const c = checks[bad] as Extract<KeyCheck, { ok: false }>;
      return lines.length > 1
        ? t('setup.admin.key.line', { n: bad + 1, error: t(`setup.admin.key.error.${c.error}`) })
        : t(`setup.admin.key.error.${c.error}`);
    }
    if (keyOnly && !hasValidKey) return t('setup.admin.keyOnly.needKey');
    return undefined;
  });
</script>

<div class="admin">
  <div class="grid">
    <section class="panel" aria-labelledby="{uid}-pw-title">
      <div class="head">
        <span class="ico"><Icon name="firewall" size={22} /></span>
        <div class="head-text">
          <strong id="{uid}-pw-title">{t('setup.admin.password.title')}</strong>
          <span class="muted">{t('setup.admin.password.sub')}</span>
        </div>
      </div>
      <TextField
        id="{uid}-pw"
        label={t('setup.admin.password.label')}
        type={show ? 'text' : 'password'}
        autocomplete="new-password"
        autocapitalize="off"
        spellcheck="false"
        bind:value={password}
        strength={password ? level : undefined}
        error={server.password}
        hint={passwordSet && password === '' ? t('setup.admin.password.keep') : undefined}
        oninput={() => (server = { ...server, password: undefined })}
      />
      <TextField
        label={t('setup.admin.confirm.label')}
        type={show ? 'text' : 'password'}
        autocomplete="new-password"
        autocapitalize="off"
        spellcheck="false"
        bind:value={confirm}
        error={mismatch ? t('setup.admin.confirm.mismatch') : undefined}
        hint={confirm !== '' && confirm === password ? t('setup.admin.confirm.match') : undefined}
        onblur={() => (confirmLeft = true)}
      />
      <div class="row">
        <Button
          variant="ghost"
          size="sm"
          icon={show ? 'eye-off' : 'eye'}
          aria-pressed={show}
          onclick={() => (show = !show)}
        >
          {t('setup.admin.show')}
        </Button>
        <span class="muted small">{t('setup.admin.password.rule', { min: MIN_LENGTH })}</span>
      </div>
      <div class="tip">
        <span class="tip-ico"><Icon name="info" size={18} /></span>
        <span>
          <strong>{t('setup.admin.tip.title')}</strong>
          {tipBefore}<span class="mono">{t('setup.admin.tip.example')}</span>{tipAfter}
        </span>
      </div>
    </section>

    <section class="panel" aria-labelledby="{uid}-ssh-title">
      <div class="head-text">
        <h2 id="{uid}-ssh-title" class="text-heading">{t('setup.admin.ssh.title')}</h2>
        <p class="muted">{t('setup.admin.ssh.sub')}</p>
      </div>
      <Toggle
        label={t('setup.admin.keyOnly.label')}
        description={t('setup.admin.keyOnly.text')}
        bind:checked={keyOnly}
        onchange={onKeyOnly}
      />
      {#if keyOnlyRefused && !keyOnly}
        <Banner tone="danger" title={t('setup.admin.keyOnly.refused.title')}>
          {t('setup.admin.keyOnly.refused.body')}
        </Banner>
      {:else if keyOnly}
        <Banner tone="warning" title={t('setup.admin.keyOnly.warn.title')}>
          {t('setup.admin.keyOnly.warn.body')}
        </Banner>
      {/if}
      <div class="field">
        <label class="label" for="{uid}-keys">{t('setup.admin.keys.label')}</label>
        <textarea
          id="{uid}-keys"
          class={['keys', keysError && 'invalid']}
          rows="4"
          spellcheck="false"
          autocapitalize="off"
          autocomplete="off"
          placeholder={t('setup.admin.keys.placeholder')}
          aria-invalid={keysError ? 'true' : undefined}
          aria-describedby="{uid}-keys-msg"
          bind:value={keysText}
          bind:this={keysBox}
          oninput={() => {
            touched = true;
            server = { ...server, keys: undefined };
            if (hasValidKey) keyOnlyRefused = false;
          }}></textarea>
        {#if keysError}
          <span id="{uid}-keys-msg" class="error">{keysError}</span>
        {:else}
          <span id="{uid}-keys-msg" class="hint">
            {hintBefore}<span class="mono">~/.ssh/id_ed25519.pub</span>{hintAfter}
          </span>
        {/if}
      </div>
      <ul class="found" aria-label={t('setup.admin.keys.found')} aria-live="polite">
        {#each checks as c, i (i)}
          <li class="key">
            {#if c.ok}
              <Badge tone="success">{t('setup.admin.key.valid')}</Badge>
              <span class="muted small num meta">
                {[
                  c.key.kind === 'RSA' ? `RSA ${c.key.bits}` : c.key.kind,
                  c.key.comment,
                  short(c.key.fingerprint),
                ]
                  .filter(Boolean)
                  .join(' · ')}
              </span>
            {:else}
              <Badge tone="danger">{t('setup.admin.key.invalid')}</Badge>
              <span class="muted small meta">{t(`setup.admin.key.error.${c.error}`)}</span>
            {/if}
          </li>
        {/each}
      </ul>
      <div class="add">
        <Button variant="ghost" size="sm" icon="plus" onclick={() => void addKey()}>
          {t(lines.length ? 'setup.admin.keys.addAnother' : 'setup.admin.keys.add')}
        </Button>
      </div>
      <details class="adv">
        <summary>{t('setup.admin.advanced')}</summary>
        <pre class="mono">/etc/shadow            {t('setup.admin.advanced.shadow')}
/etc/dropbear/authorized_keys
/etc/config/dropbear
  option PasswordAuth '{keyOnly ? 'off' : 'on'}'
  option RootPasswordAuth '{keyOnly ? 'off' : 'on'}'</pre>
      </details>
    </section>
  </div>
</div>

<style>
  .admin {
    container-type: inline-size;
  }
  .grid {
    display: grid;
    grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
    gap: 16px;
    align-items: start;
  }
  @container (max-width: 760px) {
    .grid {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  .panel {
    display: flex;
    flex-direction: column;
    gap: 18px;
    min-width: 0;
    padding: 20px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
  .head {
    display: flex;
    align-items: center;
    gap: 12px;
  }
  .ico {
    width: 44px;
    height: 44px;
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    border-radius: var(--radius-md);
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .head-text {
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .head-text strong {
    font-size: 15px;
  }
  h2,
  p {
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
    font-family: var(--font-mono);
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    flex-wrap: wrap;
    gap: 8px 12px;
  }
  .tip {
    display: flex;
    gap: 12px;
    align-items: flex-start;
    padding: 12px 14px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 13px;
    line-height: 19px;
  }
  .tip-ico {
    color: var(--accent);
    margin-top: 1px;
    display: flex;
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 6px;
    min-width: 0;
  }
  .label {
    font-size: 13px;
    font-weight: 500;
    line-height: 18px;
  }
  .keys {
    box-sizing: border-box;
    width: 100%;
    resize: vertical;
    padding: 10px 12px;
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    background: var(--surface);
    color: var(--ink);
    font-family: var(--font-mono);
    font-size: 13px;
    line-height: 18px;
    outline: none;
  }
  .keys::placeholder {
    color: var(--ink-muted);
  }
  .keys:focus {
    border-color: var(--accent);
    box-shadow: 0 0 0 1px var(--accent);
  }
  .keys.invalid {
    border-color: var(--danger);
    box-shadow: 0 0 0 1px var(--danger);
  }
  .hint,
  .error {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .error {
    color: var(--danger);
    font-weight: 500;
  }
  .found {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .found:empty {
    display: none;
  }
  .key {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px 10px;
    padding: 10px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .meta {
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .add {
    display: flex;
    justify-content: flex-end;
    margin-top: -8px;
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
    padding: 10px 0;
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
    font-size: 12px;
    line-height: 18px;
  }
  @media (pointer: coarse) {
    .keys {
      font-size: 16px;
    }
    .adv summary {
      min-height: 44px;
      display: flex;
      align-items: center;
      box-sizing: border-box;
    }
  }
</style>
