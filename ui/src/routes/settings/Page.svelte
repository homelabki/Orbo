<!--
  @component
  Settings (#64): the root password and SSH sign-in (`orbo.admin`), Force HTTPS and how long you stay
  signed in, the router's name, time zone and clock, theme and language, the dashboard's quick toggles,
  re-running the setup wizard, and About. Hostname, time zone, Force HTTPS and quick toggles are staged
  into safe apply; Force HTTPS is only offered over HTTPS so the redirect cannot cut this browser off.
  Never touches LuCI's `uhttpd.main`.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, isDemo, ok, type ChangeOp, type Result, type UciConfig } from '$api';
  import { LANGUAGE_NAMES, lang, languages, setLanguagePreference, t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { luciUrl } from '$lib/luci';
  import { href } from '$lib/router.svelte';
  import { getSignOutAfter, setSignOutAfter, SIGN_OUT_CHOICES, DEFAULT_SHORT } from '$lib/signout';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { getThemePreference, setThemePreference, type ThemePreference } from '$lib/theme';
  import { toast } from '$lib/toast.svelte';
  import { VERSION } from '$lib/version';
  import Segmented from '../internet/Segmented.svelte';
  import { strength, MIN_LENGTH } from '../setup/admin/strength';
  import {
    forceHttps,
    hostnameError,
    httpsOps,
    QUICK,
    QUICK_MAX,
    quickOf,
    quickOps,
    routerOps,
    systemSection,
    toggleQuick,
    type Configs,
    type QuickId,
  } from './model';

  const CONFIGS = ['system', 'orbo', 'dhcp'] as const;
  async function loadConfigs(): Promise<Result<Configs>> {
    const rs = await Promise.all(CONFIGS.map((c) => backend.uci.get(c)));
    const out: Configs = {};
    for (const [i, r] of rs.entries()) {
      if (r.ok) out[CONFIGS[i]!] = r.data as UciConfig;
      else if (r.error.kind !== 'not-found') return r;
    }
    return ok(out);
  }

  const cfg = resource(loadConfigs);
  const admin = resource(() => backend.admin.status());
  const board = resource(() => backend.system.board());
  // luci (#201): only shown when LuCI itself is installed, not merely uhttpd on port 80.
  const luci = resource(() => backend.maintenance.status());
  const info = resource(() => backend.system.info(), { poll: 30_000 });
  const zones = resource(() => backend.wizard.timezones());

  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seen !== null && k !== seen) void cfg.reload();
      seen = k;
    });
  });

  async function stage(ops: ChangeOp[], label: string): Promise<boolean> {
    if (!ops.length) return true;
    const r = await apply.stage(ops, label);
    if (r.ok) {
      toast({ tone: 'info', title: t('settings.staged'), body: t('settings.stagedBody') });
      void cfg.reload();
      return true;
    }
    const d = describeError(r.error);
    toast({
      tone: 'danger',
      title: t('settings.stageFailed'),
      body: r.error.kind === 'conflict' ? t('apply.conflict.stage') : `${d.reason} ${d.fix}`,
    });
    return false;
  }

  /* ── admin ─────────────────────────────────────────────────────────── */

  let pwOpen = $state(false);
  let pw = $state('');
  let pw2 = $state('');
  let pwBusy = $state(false);
  let pwError = $state<string | null>(null);
  const pwIssue = $derived(
    !pw
      ? null
      : [...pw].length < MIN_LENGTH
        ? t('settings.pw.short', { min: MIN_LENGTH })
        : pw2 && pw2 !== pw
          ? t('settings.pw.mismatch')
          : null,
  );
  async function savePassword() {
    if (pwIssue || !pw || pw !== pw2) return;
    pwBusy = true;
    const r = await backend.admin.setPassword(pw);
    pwBusy = false;
    if (r.ok) {
      admin.data = r.data;
      pwOpen = false;
      pw = pw2 = '';
      pwError = null;
      toast({ tone: 'success', title: t('settings.pw.done') });
    } else {
      const code = r.error.fields?.password;
      pwError = code ? t(`settings.pw.error.${code}`, { min: MIN_LENGTH }) : describeError(r.error).reason;
    }
  }

  let sshBusy = $state(false);
  async function setKeyOnly(on: boolean) {
    sshBusy = true;
    const r = await backend.admin.setSsh(on);
    sshBusy = false;
    if (r.ok) admin.data = r.data;
    else
      toast({
        tone: 'danger',
        title: t('settings.ssh.failed'),
        body: r.error.fields?.key_only === 'no-key' ? t('settings.ssh.noKey') : describeError(r.error).reason,
      });
  }

  /* ── access ────────────────────────────────────────────────────────── */

  const overHttps = location.protocol === 'https:' || isDemo;
  const host = location.hostname.includes(':') ? `[${location.hostname}]` : location.hostname;
  const httpsUrl = `https://${host}:8889/#/settings`;
  const https = $derived(cfg.data ? forceHttps(cfg.data) : false);
  let signOut = $state(String(getSignOutAfter() ?? DEFAULT_SHORT));
  const signOutOptions = [
    ...(getSignOutAfter() === null
      ? [{ value: String(DEFAULT_SHORT), label: t('settings.signout.30m') }]
      : []),
    ...SIGN_OUT_CHOICES.map((s) => ({ value: String(s), label: t(`settings.signout.${s}`) })),
  ];
  $effect(() => {
    const v = Number(signOut);
    if ((SIGN_OUT_CHOICES as readonly number[]).includes(v)) untrack(() => setSignOutAfter(v));
  });

  /* ── router ────────────────────────────────────────────────────────── */

  let hostname = $state('');
  let zonename = $state('');
  let routerKey = '';
  $effect(() => {
    const s = cfg.data ? systemSection(cfg.data) : undefined;
    const k = `${s?.hostname}|${s?.zonename}`;
    untrack(() => {
      if (s && k !== routerKey) {
        hostname = String(s.hostname ?? '');
        zonename = String(s.zonename ?? 'UTC');
        routerKey = k;
      }
    });
  });
  const hostErr = $derived(hostnameError(hostname));
  const tz = $derived(zones.data?.find((z) => z.name === zonename)?.tz);
  const routerChanges = $derived(cfg.data ? routerOps(cfg.data, hostname, zonename, tz) : []);
  const domain = $derived(
    String(Object.values(cfg.data?.dhcp ?? {}).find((x) => x['.type'] === 'dnsmasq')?.domain ?? 'lan'),
  );
  const zoneOptions = $derived(
    (zones.data ?? [{ name: zonename, tz: '' }]).map((z) => ({ value: z.name, label: z.name })),
  );
  const clock = $derived.by(() => {
    const lt = info.data?.localtime;
    if (lt === undefined) return null;
    // `localtime` is the router's wall clock expressed as if it were UTC.
    const d = new Date(lt * 1000);
    return {
      time: d.toLocaleTimeString([], {
        hour: '2-digit',
        minute: '2-digit',
        hourCycle: 'h23',
        timeZone: 'UTC',
      }),
      date: d.toLocaleDateString([], {
        weekday: 'short',
        day: 'numeric',
        month: 'short',
        year: 'numeric',
        timeZone: 'UTC',
      }),
    };
  });
  const ntpOn = $derived(
    Object.values(cfg.data?.system ?? {}).some((s) => s['.type'] === 'timeserver' && s.enabled !== '0'),
  );

  /* ── appearance, dashboard ─────────────────────────────────────────── */

  // Language (#80): saved per browser; the page reloads so every screen is in the new language.
  function changeLanguage(code: string) {
    if (code === lang()) return;
    setLanguagePreference(code);
    location.reload();
  }

  let theme = $state<ThemePreference>(getThemePreference());
  $effect(() => {
    const v = theme;
    untrack(() => setThemePreference(v));
  });

  let quick = $state<QuickId[]>([]);
  let quickKey = '';
  $effect(() => {
    const q = cfg.data ? quickOf(cfg.data) : null;
    const k = q?.join(',') ?? '';
    untrack(() => {
      if (q && k !== quickKey) {
        quick = q;
        quickKey = k;
      }
    });
  });
  const quickChanges = $derived(cfg.data ? quickOps(cfg.data, quick) : []);

  const advanced = $derived.by(() => {
    const s = cfg.data ? systemSection(cfg.data) : undefined;
    return [
      `/etc/config/system › system`,
      `option hostname '${s?.hostname ?? ''}'`,
      `option zonename '${s?.zonename ?? ''}'`,
      `option timezone '${s?.timezone ?? ''}'`,
      `/etc/config/orbo › main`,
      `option force_https '${cfg.data?.orbo?.main?.force_https ?? '0'}'`,
      `→ uhttpd 'orbo' (ports 8888, 8889) › redirect_https, set by /etc/init.d/orbo-https`,
      `/etc/config/dropbear › PasswordAuth '${admin.data?.ssh.key_only ? 'off' : 'on'}'`,
    ].join('\n');
  });

  const changedOn = (ts: number) =>
    new Date(ts * 1000).toLocaleDateString([], { day: 'numeric', month: 'short', year: 'numeric' });
  const memory = $derived(info.data ? formatSize(info.data.memory.total) : '');
</script>

<h2 class="title">{t('settings.head')}</h2>

{#if cfg.status === 'loading' && !cfg.data}
  <LoadingSkeleton shape="grid" count={4} what={t('settings.what')} />
{:else if !cfg.data}
  {#if cfg.error}
    <ErrorBanner
      error={cfg.error}
      what={t('settings.what')}
      reassure
      at={cfg.failedAt}
      retrying={cfg.refreshing}
      onRetry={cfg.reload}
    />
  {/if}
{:else}
  <div class="grid">
    <div class="col">
      <Card title={t('settings.pw.title')}>
        <div class="row">
          <div class="text">
            <strong>{t('settings.pw.label')}</strong>
            <span class="muted small">
              {t('settings.pw.used')}
              {#if admin.data?.password_changed}{t('settings.pw.changed', {
                  date: changedOn(admin.data.password_changed),
                })}{/if}
            </span>
          </div>
          <Button onclick={() => (pwOpen = true)}>{t('settings.pw.change')}</Button>
        </div>
        <div class="row">
          <Toggle
            label={t('settings.ssh.label')}
            description={t(admin.data?.ssh.keys ? 'settings.ssh.text' : 'settings.ssh.textNoKey')}
            checked={admin.data?.ssh.key_only ?? false}
            disabled={sshBusy || !admin.data || (!admin.data.ssh.keys && !admin.data.ssh.key_only)}
            onchange={(e) => setKeyOnly((e.currentTarget as HTMLInputElement).checked)}
          />
        </div>
      </Card>

      <Card title={t('settings.access.title')}>
        <div class="row">
          <Toggle
            label={t('settings.https.label')}
            description={t('settings.https.text')}
            checked={https}
            disabled={!overHttps && !https}
            onchange={(e) =>
              void stage(httpsOps((e.currentTarget as HTMLInputElement).checked), t('settings.https.change'))}
          />
        </div>
        {#if !overHttps && !https}
          <p class="note">
            <Icon name="info" size={18} />
            <span>{t('settings.https.openFirst')} <a href={httpsUrl}>{t('settings.https.open')}</a></span>
          </p>
        {/if}
        <div class="row">
          <div class="text">
            <strong>{t('settings.signout.label')}</strong>
            <span class="muted small">{t('settings.signout.text')}</span>
          </div>
          <Select
            class="pick"
            label={t('settings.signout.label')}
            options={signOutOptions}
            bind:value={signOut}
          />
        </div>
        <div class="row">
          <div class="text">
            <strong>{t('settings.delay.label')}</strong>
            <span class="muted small">{t('settings.delay.text')}</span>
          </div>
          <span class="small">{t('settings.delay.value')}</span>
        </div>
      </Card>

      <Card title={t('settings.router.title')}>
        <div class="row">
          <div class="text">
            <strong>{t('settings.hostname.label')}</strong>
            <span class="muted small">{t('settings.hostname.text')}</span>
          </div>
          <TextField
            class="pick"
            label={t('settings.hostname.label')}
            mono
            bind:value={hostname}
            hint={hostErr ? undefined : t('settings.hostname.hint', { name: `${hostname}.${domain}` })}
            error={hostErr ? t(`settings.hostname.error.${hostErr}`) : undefined}
          />
        </div>
        <div class="row">
          <div class="text">
            <strong>{t('settings.tz.label')}</strong>
            <span class="muted small">{t('settings.tz.text')}</span>
          </div>
          <Select class="pick" label={t('settings.tz.label')} options={zoneOptions} bind:value={zonename} />
        </div>
        <div class="row">
          <div class="text">
            <strong>{t('settings.time.label')}</strong>
            <span class="muted small">
              {clock ? t(ntpOn ? 'settings.time.ntp' : 'settings.time.noNtp', { date: clock.date }) : ''}
            </span>
          </div>
          {#if clock}
            <strong class="num big">{clock.time}</strong>
            {#if ntpOn}<Badge tone="success">{t('settings.time.synced')}</Badge>{/if}
          {/if}
        </div>
        <div class="actions">
          <Button
            variant="primary"
            disabled={!routerChanges.length || !!hostErr}
            onclick={() => void stage(routerChanges, t('settings.router.change'))}
          >
            {t('settings.save')}
          </Button>
        </div>
        <details>
          <summary>{t('settings.advanced')}</summary>
          <pre class="mono">{advanced}</pre>
        </details>
      </Card>
    </div>

    <div class="col">
      <Card title={t('settings.look.title')}>
        <div class="row">
          <div class="text">
            <strong>{t('settings.theme.label')}</strong>
            <span class="muted small">{t('settings.theme.text')}</span>
          </div>
          <Segmented
            label={t('settings.theme.label')}
            options={[
              { value: 'system', label: t('settings.theme.system') },
              { value: 'light', label: t('settings.theme.light') },
              { value: 'dark', label: t('settings.theme.dark') },
            ]}
            bind:value={theme}
          />
        </div>
        <div class="row">
          <div class="text">
            <strong>{t('settings.lang.label')}</strong>
            <span class="muted small">{t('settings.lang.text')}</span>
          </div>
          <Select
            class="pick"
            label={t('settings.lang.label')}
            options={languages.map((code) => ({ value: code, label: LANGUAGE_NAMES[code] ?? code }))}
            value={lang()}
            onchange={(e) => changeLanguage(e.currentTarget.value)}
          />
        </div>
      </Card>

      <Card title={t('settings.dash.title')}>
        <div class="text">
          <strong>{t('settings.quick.label')}</strong>
          <span class="muted small">{t('settings.quick.text', { max: QUICK_MAX })}</span>
        </div>
        <div class="quick" role="group" aria-label={t('settings.quick.label')}>
          {#each QUICK as q (q.id)}
            {@const on = quick.includes(q.id)}
            <button
              type="button"
              class={['q', on && 'on']}
              aria-pressed={on}
              disabled={!on && quick.length >= QUICK_MAX}
              onclick={() => (quick = toggleQuick(quick, q.id))}
            >
              <Icon name={q.icon} size={18} />
              <span>{t(`settings.quick.${q.id}`)}</span>
              {#if on}<Icon name="check" size={16} class="tick" />{/if}
            </button>
          {/each}
        </div>
        <span class="muted small">
          {quick.length >= QUICK_MAX
            ? t('settings.quick.full', { count: quick.length, max: QUICK_MAX })
            : t('settings.quick.count', { count: quick.length, max: QUICK_MAX })}
        </span>
        <div class="actions">
          <Button
            variant="primary"
            disabled={!quickChanges.length}
            onclick={() => void stage(quickChanges, t('settings.quick.change'))}
          >
            {t('settings.save')}
          </Button>
        </div>
      </Card>

      <Card title={t('settings.setup.title')}>
        <div class="row">
          <div class="text">
            <strong>{t('settings.setup.label')}</strong>
            <span class="muted small">{t('settings.setup.text')}</span>
          </div>
          <Button href={href('/setup')} icon="refresh">{t('settings.setup.run')}</Button>
        </div>
      </Card>

      <Card title={t('settings.about.title')}>
        <dl class="about">
          <dt>Orbo</dt>
          <dd class="num">{VERSION}</dd>
          {#if board.data}
            <dt>OpenWrt</dt>
            <dd class="num">{board.data.release.version} ({board.data.release.revision})</dd>
            <dt>{t('settings.about.router')}</dt>
            <dd>{[board.data.model, board.data.release.target, memory].filter(Boolean).join(' · ')}</dd>
          {/if}
          <dt>{t('settings.about.address')}</dt>
          <dd>{t('settings.about.ports')}</dd>
          <dt>{t('settings.about.license')}</dt>
          <dd>Apache-2.0</dd>
          {#if luci.data?.luci.installed}
            {@const l = luci.data.luci}
            <dt>LuCI</dt>
            <dd>
              {l.http_port == null
                ? t('settings.about.luciNoPort')
                : t('settings.about.luci', { port: l.http_port })}
              <a href={luciUrl(undefined, undefined, l)} target="_blank" rel="noopener noreferrer">
                {t('settings.about.openLuci')}
                <Icon name="external" size={14} />
              </a>
            </dd>
          {/if}
        </dl>
        <p class="note ok">
          <Icon name="check" size={18} />
          <span>{t('settings.about.privacy')}</span>
        </p>
      </Card>
    </div>
  </div>
{/if}

<Modal open={pwOpen} title={t('settings.pw.modal')} onClose={() => (pwOpen = false)} busy={pwBusy}>
  <form
    class="pwform"
    onsubmit={(e) => {
      e.preventDefault();
      void savePassword();
    }}
  >
    <p class="muted small">{t('settings.pw.modalText')}</p>
    <TextField
      label={t('settings.pw.new')}
      type="password"
      autocomplete="new-password"
      bind:value={pw}
      strength={pw ? strength(pw) : undefined}
    />
    <TextField
      label={t('settings.pw.confirm')}
      type="password"
      autocomplete="new-password"
      bind:value={pw2}
      error={pwIssue ?? pwError ?? undefined}
    />
    <div class="actions end">
      <Button variant="ghost" type="button" onclick={() => (pwOpen = false)}>{t('settings.cancel')}</Button>
      <Button variant="primary" type="submit" disabled={pwBusy || !pw || pw !== pw2 || !!pwIssue}>
        {t('settings.pw.save')}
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
  .col {
    grid-column: span 12;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  @media (min-width: 1180px) {
    .col {
      grid-column: span 6;
    }
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px 16px;
    padding: 10px 0;
    border-bottom: 1px solid var(--border);
  }
  .row:last-of-type {
    border-bottom: 0;
  }
  .row > :global(.toggle),
  .row > :global(label) {
    flex: 1;
  }
  .text {
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .row .text {
    flex: 1 1 220px;
  }
  .row :global(.pick) {
    width: 240px;
    max-width: 100%;
  }
  .row :global(.pick .label) {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .note {
    display: flex;
    gap: 10px;
    align-items: flex-start;
    margin: 0;
    padding: 12px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    font-size: 13px;
    line-height: 18px;
  }
  .note :global(svg) {
    color: var(--accent-ink);
    flex-shrink: 0;
  }
  .note.ok :global(svg) {
    color: var(--success);
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .big {
    font-size: 20px;
  }
  .actions {
    display: flex;
    gap: 10px;
    flex-wrap: wrap;
  }
  .actions.end {
    justify-content: flex-end;
  }
  .quick {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(min(100%, 180px), 1fr));
    gap: 8px;
  }
  .q {
    display: flex;
    align-items: center;
    gap: 10px;
    min-height: 44px;
    padding: 0 12px;
    border-radius: var(--radius-md);
    border: 1px solid var(--border);
    background: var(--surface);
    color: var(--ink);
    font: inherit;
    font-size: 14px;
    text-align: left;
    cursor: pointer;
  }
  .q.on {
    border-color: var(--accent);
    background: var(--accent-tint);
  }
  .q:disabled {
    opacity: 0.5;
    cursor: not-allowed;
  }
  .q span {
    flex: 1;
  }
  .q:focus-visible {
    outline: 2px solid var(--accent);
    outline-offset: 2px;
  }
  .about {
    display: grid;
    grid-template-columns: max-content 1fr;
    gap: 8px 16px;
    margin: 0;
    font-size: 13px;
  }
  .about dt {
    color: var(--ink-muted);
  }
  .about dd {
    margin: 0;
    overflow-wrap: anywhere;
  }
  details summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
  .mono {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
  .pwform {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
</style>
