<!--
  @component
  Access point updates (#394). On the main router: the Orbo version of each device that follows it (#354), and
  updating those that allow it, one at a time; the router keeps the queue, so this page may be closed. On an access
  point, a satellite or a switch: whether the main router may start its update (off by default), or the field for the
  main router's code when it follows none. Updates only: nothing else of another router is shown or managed here.
  Shows nothing on a router no access point follows.
-->
<script lang="ts">
  import { backend, type ApUpdatePeer, type ApUpdates, type Result } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { switchMode } from '$lib/switch-mode.svelte';
  import { plainVersion } from './selfupdate';

  const view = resource(() => backend.wifiSync.updates(), { poll: 10_000 });
  const d = $derived(view.data);
  const queue = $derived(d?.queue);
  const busy = $derived(queue?.state === 'running' || queue?.state === 'stopping');
  const ready = $derived((d?.peers ?? []).filter((p) => p.updates === 'on' && p.behind && !p.away));

  let working = $state(false);
  let failure = $state<string | null>(null);
  let codeError = $state<string | undefined>();
  let code = $state('');
  let asking = $state<ApUpdatePeer[] | null>(null);

  const ITEM_TONE = {
    waiting: 'neutral',
    sent: 'info',
    running: 'info',
    done: 'success',
    failed: 'danger',
    skipped: 'neutral',
  } as const;

  async function run(call: () => Promise<Result<ApUpdates>>) {
    working = true;
    failure = null;
    const r = await call();
    working = false;
    if (r.ok) view.data = r.data;
    else {
      const e = describeError(r.error);
      // The list on screen was a few seconds old: the reload below shows why.
      failure = r.error.fields?.ids ? t('settings.aps.changed') : `${e.reason} ${e.fix}`;
      void view.reload();
    }
  }

  async function start() {
    const ids = (asking ?? []).map((p) => p.id);
    asking = null;
    await run(() => backend.wifiSync.updatesStart(ids));
  }

  async function leave() {
    working = true;
    failure = null;
    const r = await backend.wifiSync.leave();
    working = false;
    if (r.ok) void view.reload();
    else failure = describeError(r.error).reason;
  }

  async function join(e: SubmitEvent) {
    e.preventDefault();
    working = true;
    failure = null;
    codeError = undefined;
    const r = await backend.wifiSync.join(code);
    working = false;
    if (r.ok) {
      code = '';
      void view.reload();
    } else if (r.error.fields?.code) codeError = t(`wifi.sync.error.code.${r.error.fields.code}`);
    else failure = describeError(r.error).reason;
  }

  function note(p: ApUpdatePeer): string {
    if (p.away) return t('settings.aps.away');
    if (p.updates !== 'on') return t(`settings.aps.note.${p.updates}`);
    return t(p.behind ? 'settings.aps.behind' : 'settings.aps.current');
  }
</script>

{#if d && (d.role === 'follower' || d.peers?.length)}
  <div id="ap-updates">
    <Card title={t(d.role === 'main' ? 'settings.aps.title' : 'settings.aps.titleFollower')}>
      <div class="body">
        {#if d.role === 'main'}
          <p class="muted small">{t('settings.aps.lead')}</p>
          <ul>
            {#each d.peers ?? [] as p (p.id)}
              <li>
                <div class="who">
                  <strong>{p.name}</strong>
                  <span class="muted small">
                    {p.version ? `Orbo ${plainVersion(p.version)} · ${note(p)}` : note(p)}
                  </span>
                </div>
                {#if !busy && ready.includes(p)}
                  <Button
                    size="sm"
                    disabled={working}
                    aria-label={t('settings.aps.updateNamed', { name: p.name })}
                    onclick={() => (asking = [p])}
                  >
                    {t('settings.aps.update')}
                  </Button>
                {/if}
              </li>
            {/each}
          </ul>
          {#if !busy && ready.length > 1}
            <div>
              <Button variant="primary" disabled={working} onclick={() => (asking = [...ready])}>
                {t('settings.aps.updateAll')}
              </Button>
            </div>
          {/if}

          {#if queue}
            <div class="queue" aria-live="polite">
              {#if queue.state === 'stopped'}
                <Banner tone="danger" flat>{t('settings.aps.queue.stopped')}</Banner>
              {:else}
                <strong class="small">{t(`settings.aps.queue.${queue.state}`)}</strong>
              {/if}
              <ul>
                {#each queue.items as i (i.id)}
                  <li>
                    <div class="who">
                      <span>{i.name}</span>
                      {#if i.error}
                        <span class="muted small">{t(`settings.aps.error.${i.error}`)}</span>
                      {/if}
                    </div>
                    <Badge tone={ITEM_TONE[i.state]}>{t(`settings.aps.item.${i.state}`)}</Badge>
                  </li>
                {/each}
              </ul>
              {#if busy}
                <p class="muted small">{t('settings.aps.queue.hint')}</p>
              {/if}
              {#if queue.state === 'running' && queue.items.filter((i) => i.state === 'waiting').length}
                <div>
                  <Button
                    size="sm"
                    disabled={working}
                    onclick={() => run(() => backend.wifiSync.updatesStop())}
                  >
                    {t('settings.aps.stop')}
                  </Button>
                </div>
              {/if}
            </div>
          {/if}
        {:else if d.link}
          <Toggle
            label={t('settings.aps.allow')}
            description={t('settings.aps.allowText', { main: d.link.main })}
            checked={d.link.allowed}
            disabled={working}
            onchange={(e) => {
              const on = e.currentTarget.checked;
              void run(() => backend.wifiSync.updatesAllow(on));
            }}
          />
          <!-- A switch without radios (#401) has no Wi-Fi screen, where this button is on an access point. -->
          {#if switchMode.hides('wifi')}
            <div>
              <Button size="sm" variant="danger-quiet" disabled={working} onclick={leave}>
                {t('wifi.sync.leave')}
              </Button>
            </div>
          {/if}
        {:else}
          <p class="muted small">{t('settings.aps.joinText')}</p>
          <form onsubmit={join}>
            <TextField
              label={t('wifi.sync.code')}
              hint={t('wifi.sync.codeHint')}
              mono
              autocomplete="off"
              spellcheck="false"
              error={codeError}
              bind:value={code}
            />
            <div>
              <Button type="submit" disabled={working || !code.trim()}>{t('wifi.sync.join')}</Button>
            </div>
          </form>
        {/if}
        {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
      </div>
    </Card>
  </div>
{/if}

{#if asking}
  <Modal
    open
    icon="arrow-down"
    title={asking.length === 1
      ? t('settings.aps.confirm.one', { name: asking[0]!.name })
      : t('settings.aps.confirm.many', { count: asking.length })}
    description={t('settings.aps.confirm.text')}
    onClose={() => (asking = null)}
  >
    {#snippet footer()}
      <Button onclick={() => (asking = null)}>{t('common.cancel')}</Button>
      <Button variant="primary" onclick={() => void start()}>{t('settings.aps.update')}</Button>
    {/snippet}
  </Modal>
{/if}

<style>
  .body,
  .queue,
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
</style>
