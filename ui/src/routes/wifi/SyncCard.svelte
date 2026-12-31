<!--
  @component
  Wi-Fi sync (#354). On the main router: the access points that follow its Wi-Fi settings, whether each is up
  to date, adding one (its code is shown once) and removing one. On an access point or a satellite: the main
  router it follows and how the last sync went, or the field for its code. Not safe apply: each access point
  applies what it receives through its own.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type Result, type WifiSyncPeer, type WifiSyncStatus } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { describeError } from '$lib/states/describe';
  import { ago, netName } from './format';

  interface Props {
    status: WifiSyncStatus;
    onchange: (s: WifiSyncStatus) => void;
  }
  let { status: s, onchange }: Props = $props();

  const TONE = {
    ok: 'success',
    pending: 'info',
    failed: 'danger',
    away: 'warning',
    never: 'neutral',
  } as const;
  const LINK_TONE = {
    ok: 'success',
    pending: 'info',
    failed: 'danger',
    busy: 'info',
    offline: 'warning',
  } as const;

  let name = $state('');
  let code = $state('');
  let busy = $state(false);
  let failure = $state<string | null>(null);
  let fieldError = $state<string | undefined>();
  /** The code just made: shown once. */
  let made = $state<{ name: string; code: string } | null>(null);
  let removing = $state<WifiSyncPeer | null>(null);
  let copied = $state(false);
  let now = $state(Date.now());

  $effect(() => {
    void s;
    untrack(() => (now = Date.now()));
  });

  async function run<T>(call: () => Promise<Result<T>>, then: (d: T) => void, field?: string) {
    failure = null;
    fieldError = undefined;
    busy = true;
    const r = await call();
    busy = false;
    if (r.ok) return then(r.data);
    const bad = field ? r.error.fields?.[field] : undefined;
    if (bad) fieldError = t(`wifi.sync.error.${field}.${bad}`);
    else if (r.error.fields?.wifi) failure = t('wifi.sync.notReady');
    else if (r.error.fields?.peers) failure = t('wifi.sync.tooMany');
    else {
      const d = describeError(r.error);
      failure = `${d.reason} ${d.fix}`;
    }
  }

  function add(e: SubmitEvent) {
    e.preventDefault();
    const n = name.trim();
    void run(
      () => backend.wifiSync.addPeer(n),
      (d) => {
        made = { name: n, code: d.code };
        name = '';
        onchange(d.status);
      },
      'name',
    );
  }

  function join(e: SubmitEvent) {
    e.preventDefault();
    void run(
      () => backend.wifiSync.join(code),
      (d) => {
        code = '';
        onchange(d);
      },
      'code',
    );
  }

  function remove(p: WifiSyncPeer) {
    void run(() => backend.wifiSync.removePeer(p.id), onchange).then(() => (removing = null));
  }

  // Only on HTTPS (or localhost): over plain HTTP the browser has no clipboard, the code is selected by a click.
  const canCopy = typeof navigator !== 'undefined' && !!navigator.clipboard;
  async function copy() {
    try {
      await navigator.clipboard.writeText(made?.code ?? '');
      copied = true;
      setTimeout(() => (copied = false), 2000);
    } catch {
      copied = false;
    }
  }
</script>

<Card title={t(s.role === 'main' ? 'wifi.sync.title' : 'wifi.sync.titleFollower')}>
  <div class="body">
    {#if s.role === 'main'}
      <p class="muted">{t('wifi.sync.lead')}</p>
      {#if s.unsupported?.length}
        <Banner tone="warning" flat>
          {t('wifi.sync.unsupported', { nets: s.unsupported.map(netName).join(', ') })}
        </Banner>
      {/if}
      {#if s.peers?.length}
        <ul>
          {#each s.peers as p (p.id)}
            <li>
              <div class="who">
                <strong>{p.name}</strong>
                <span class="muted small">
                  {p.seen ? t('wifi.sync.seen', { ago: ago(p.seen, now) }) : t('wifi.sync.unseen')}
                </span>
              </div>
              <Badge tone={TONE[p.state]}>{t(`wifi.sync.state.${p.state}`)}</Badge>
              <Button
                size="sm"
                variant="ghost"
                aria-label={t('wifi.sync.removeNamed', { name: p.name })}
                onclick={() => (removing = p)}
              >
                {t('wifi.sync.remove.go')}
              </Button>
            </li>
          {/each}
        </ul>
        {#if s.peers.some((p) => p.state === 'failed')}
          <p class="muted small">{t('wifi.sync.failedHint')}</p>
        {/if}
      {/if}
      {#if s.ready === false}
        <p class="muted small">{t('wifi.sync.notReady')}</p>
      {:else}
        <form onsubmit={add}>
          <TextField
            label={t('wifi.sync.name')}
            placeholder={t('wifi.sync.namePlaceholder')}
            maxlength={64}
            autocomplete="off"
            error={fieldError}
            bind:value={name}
          />
          <div>
            <Button variant="primary" type="submit" icon="plus" disabled={busy || !name.trim()}>
              {t('wifi.sync.add')}
            </Button>
          </div>
        </form>
      {/if}
    {:else if s.link}
      {const l = $derived(s.link)}
      <p>{t('wifi.sync.follows', { main: l.main ?? l.address })}</p>
      <div class="state">
        <Badge tone={LINK_TONE[l.state]}>{t(`wifi.sync.link.${l.state}`)}</Badge>
        {#if l.synced}<span class="muted small">
            {t('wifi.sync.synced', { ago: ago(l.synced, now) })}
          </span>{/if}
      </div>
      {#if l.state === 'offline' && l.error}
        <p class="muted small">{t(`wifi.sync.why.${l.error}`)}</p>
      {:else if l.state === 'failed' || l.state === 'busy'}
        <p class="muted small">{t(`wifi.sync.why.${l.state}`)}</p>
      {/if}
      <div class="actions">
        <Button
          variant="primary"
          disabled={busy}
          onclick={() => run(() => backend.wifiSync.syncNow(), onchange)}
        >
          {t('wifi.sync.now')}
        </Button>
        <Button
          variant="danger-quiet"
          disabled={busy}
          onclick={() => run(() => backend.wifiSync.leave(), onchange)}
        >
          {t('wifi.sync.leave')}
        </Button>
      </div>
    {:else}
      <p class="muted">{t('wifi.sync.joinLead')}</p>
      <form onsubmit={join}>
        <TextField
          label={t('wifi.sync.code')}
          hint={t('wifi.sync.codeHint')}
          mono
          autocomplete="off"
          spellcheck="false"
          error={fieldError}
          bind:value={code}
        />
        <div>
          <Button variant="primary" type="submit" disabled={busy || !code.trim()}>
            {t('wifi.sync.join')}
          </Button>
        </div>
      </form>
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>
</Card>

{#if made}
  <Modal
    open
    title={t('wifi.sync.made.title', { name: made.name })}
    description={t('wifi.sync.made.text')}
    onClose={() => (made = null)}
  >
    <code>{made.code}</code>
    <p class="muted small">{t('wifi.sync.made.secret')}</p>
    {#snippet footer()}
      {#if canCopy}
        <Button onclick={copy}>{t(copied ? 'wifi.sync.copied' : 'wifi.sync.copy')}</Button>
      {/if}
      <Button variant="primary" readonlyOk onclick={() => (made = null)}>{t('wifi.sync.made.done')}</Button>
    {/snippet}
  </Modal>
{/if}

{#if removing}
  {const p = $derived(removing)}
  <Modal
    open
    icon="alert"
    title={t('wifi.sync.remove.title', { name: p.name })}
    description={t('wifi.sync.remove.text')}
    {busy}
    onClose={() => (removing = null)}
  >
    {#snippet footer()}
      <Button onclick={() => (removing = null)}>{t('wifi.sync.remove.cancel')}</Button>
      <Button variant="danger" disabled={busy} onclick={() => remove(p)}>{t('wifi.sync.remove.go')}</Button>
    {/snippet}
  </Modal>
{/if}

<style>
  .body,
  form {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  li {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 8px 0;
    border-bottom: 1px solid var(--border);
  }
  .who {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    overflow-wrap: anywhere;
  }
  .state,
  .actions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 10px;
  }
  code {
    display: block;
    margin: 0 0 8px;
    padding: 8px 10px;
    font-family: var(--font-mono);
    font-size: 12px;
    overflow-wrap: anywhere;
    user-select: all;
    border: 1px solid var(--border);
    border-radius: var(--radius-sm, 8px);
    background: var(--surface-sunken);
  }
</style>
