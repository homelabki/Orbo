<!--
  @component
  Device approval (#358): the devices on the network that have no Internet until they are approved, each with its
  Approve button, on Clients and the dashboard. Also says when approval is on but not enforced (the router then
  lets everybody through). Renders nothing when there is nothing to say.
-->
<script lang="ts">
  import { backend, type ApprovalStatus, type Client } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { href } from '$lib/router.svelte';
  import { describeError } from '$lib/states/describe';
  import { toast } from '$lib/toast.svelte';
  import { failing, waitingOf } from './approval';

  interface Props {
    clients: Client[] | undefined;
    status: ApprovalStatus | undefined;
    onChange: () => void;
  }
  let { clients, status, onChange }: Props = $props();

  const waiting = $derived(waitingOf(clients));
  const broken = $derived(failing(status));
  let busy = $state<string | null>(null);
  let error = $state<string | null>(null);

  async function run(id: string, call: () => ReturnType<typeof backend.approval.approve>, done: string) {
    busy = id;
    error = null;
    const r = await call();
    busy = null;
    if (r.ok) toast({ title: done, tone: 'success' });
    else {
      const d = describeError(r.error);
      error = `${d.reason} ${d.fix}`;
    }
    onChange();
  }
</script>

{#if broken}
  <Banner tone="warning" title={t('approval.off.title')}>
    {t(`approval.off.${broken}`)}
    {#snippet actions()}
      <Button
        disabled={busy === 'restart'}
        onclick={() => run('restart', () => backend.approval.restart(), t('approval.restarted'))}
      >
        {t('approval.restart')}
      </Button>
    {/snippet}
  </Banner>
{/if}
{#if error && broken}<p class="error" role="alert">{error}</p>{/if}
{#if waiting.length}
  <Card
    title={waiting.length === 1
      ? t('approval.waiting.one')
      : t('approval.waiting.many', { n: waiting.length })}
  >
    <p class="muted">{t('approval.waiting.text')}</p>
    <ul>
      {#each waiting as c (c.mac)}
        <li>
          <span class="who">
            <a href={href(`/clients/${c.mac}`)}>{c.name}</a>
            <span class="muted num">
              {[c.ipv4, c.mac, c.random_mac ? t('clients.detail.private') : c.vendor]
                .filter(Boolean)
                .join(' · ')}
            </span>
          </span>
          <Button
            variant="primary"
            disabled={busy === c.mac}
            aria-label={t('approval.approveName', { name: c.name })}
            onclick={() =>
              run(c.mac, () => backend.approval.approve(c.mac), t('approval.approved', { name: c.name }))}
          >
            {t('approval.approve')}
          </Button>
        </li>
      {/each}
    </ul>
    {#if error}<p class="error" role="alert">{error}</p>{/if}
    {#if waiting.some((c) => c.random_mac)}<p class="muted">{t('approval.private')}</p>{/if}
  </Card>
{/if}

<style>
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .error {
    color: var(--danger);
    font-size: 13px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
  }
  li {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: var(--touch-target, 44px);
    padding: 8px 0;
    border-bottom: 1px solid var(--border);
  }
  li:last-child {
    border-bottom: 0;
  }
  .who {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .who a {
    color: var(--ink);
    font-weight: 600;
  }
</style>
