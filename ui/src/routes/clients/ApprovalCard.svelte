<!--
  @component
  Turns device approval (#358) on or off, staged into safe apply, and explains it: what is approved when it is
  turned on, what an unapproved device can still do, private addresses. An access point does not route the
  home's traffic: the card says where to turn it on instead.
-->
<script lang="ts">
  import { backend, type ApprovalStatus } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Card from '$lib/components/Card.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { stagedApproval } from './approval';
  import { stageError } from './detail';

  let { status }: { status: ApprovalStatus } = $props();

  const staged = $derived(stagedApproval(apply.state === 'staged' ? apply.changes : null));
  const on = $derived(staged ?? status.enabled);
  let busy = $state(false);
  let error = $state<string | null>(null);

  async function set(enabled: boolean) {
    busy = true;
    error = null;
    const r = await apply.stageVia(() =>
      backend.approval.setEnabled(enabled, t(enabled ? 'approval.label.on' : 'approval.label.off')),
    );
    if (r.ok) await apply.loadChanges();
    else error = stageError(r) ?? r.error.message;
    busy = false;
  }
</script>

<div id="approval">
  <Card title={t('approval.title')}>
    {#snippet action()}
      {#if staged !== undefined && staged !== status.enabled}
        <Badge tone="warning">{t('clients.detail.pending')}</Badge>
      {:else if status.active}
        <Badge tone="success">{t('approval.count', { n: status.approved })}</Badge>
      {/if}
    {/snippet}
    {#if status.mode && !status.enabled}
      <p>{t(`approval.mode.${status.mode}`)}</p>
    {:else}
      <Toggle
        label={t('approval.toggle')}
        description={t('approval.toggleDesc')}
        checked={on}
        disabled={busy}
        onchange={(e) => set(e.currentTarget.checked)}
      />
      {#if error}<p class="error" role="alert">{error}</p>{/if}
      {#if status.mode}<p>{t(`approval.mode.${status.mode}`)}</p>{/if}
      <ul>
        <li>{t('approval.how.known')}</li>
        <li>{t('approval.how.local')}</li>
        <li>{t('approval.private')}</li>
      </ul>
    {/if}
  </Card>
</div>

<style>
  p {
    margin: 0;
    font-size: 13px;
  }
  .error {
    color: var(--danger);
  }
  ul {
    margin: 0;
    padding-left: 18px;
    display: flex;
    flex-direction: column;
    gap: 4px;
    color: var(--ink-muted);
    font-size: 13px;
  }
</style>
