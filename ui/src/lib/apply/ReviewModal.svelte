<!--
  @component
  "Review N changes" (board ApplyFlow › 1): every staged change grouped under the label it was staged with,
  the raw `uci` lines under Advanced details, and Apply with rollback.
-->
<script lang="ts">
  import type { ApiError, PendingChange } from '$api';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { describeError } from '$lib/states/describe';
  import { describeTarget, describeValue, groupChanges, impact, rawLine } from './format';

  interface Props {
    open: boolean;
    count: number;
    /** Null while loading. */
    changes: PendingChange[] | null;
    /** Rollback timeout, seconds. */
    timeout?: number;
    busy?: boolean;
    error?: ApiError | null;
    onApply?: () => void;
    onClose?: () => void;
  }

  let { open, count, changes, timeout = 60, busy = false, error = null, onApply, onClose }: Props = $props();

  const groups = $derived(groupChanges(changes ?? []));
  const icon = $derived<IconName>(
    changes?.some((c) => c.config === 'network' || c.config === 'firewall')
      ? 'lan'
      : changes?.some((c) => c.config === 'wireless')
        ? 'wifi'
        : 'settings',
  );
  const n = $derived(changes?.length || count);
</script>

<Modal
  {open}
  title={t(n === 1 ? 'apply.review.title.one' : 'apply.review.title.other', { n })}
  description={changes?.length ? impact(changes) : undefined}
  {icon}
  width={560}
  {busy}
  onClose={() => onClose?.()}
>
  {#if changes === null}
    <p class="muted">{t('apply.review.loading')}</p>
  {:else if changes.length === 0}
    <p class="muted">{t('apply.review.empty')}</p>
  {:else}
    <div class="scroll">
      <table>
        <thead>
          <tr>
            <th scope="col">{t('apply.review.setting')}</th><th scope="col">{t('apply.review.value')}</th>
          </tr>
        </thead>
        {#each groups as g, i (g.label ?? `other-${i}`)}
          <tbody>
            <tr class="group">
              <th scope="rowgroup" colspan="2">{g.label ?? t('apply.review.other')}</th>
            </tr>
            {#each g.changes as c, j (j)}
              <tr>
                <td class="target">{c.config} · {describeTarget(c)}</td>
                <td class="value">{describeValue(c)}</td>
              </tr>
            {/each}
          </tbody>
        {/each}
      </table>
    </div>
    <details>
      <summary>{t('apply.review.advanced')}</summary>
      <pre>{changes.map(rawLine).join('\n')}</pre>
    </details>
  {/if}
  {#if error}
    <Banner tone="danger" title={t('apply.error.apply')}>
      {error.kind === 'conflict' ? t('apply.conflict.apply') : describeError(error).fix}
    </Banner>
  {/if}
  <p class="muted note">{t('apply.review.note', { n: timeout })}</p>
  {#snippet footer()}
    <Button onclick={() => onClose?.()} disabled={busy}>{t('apply.review.back')}</Button>
    <Button
      variant="primary"
      icon="check"
      onclick={() => onApply?.()}
      disabled={busy || changes?.length === 0}
    >
      {t('apply.review.apply')}
    </Button>
  {/snippet}
</Modal>

<style>
  .muted {
    margin: 0;
    color: var(--ink-muted);
  }
  .note {
    font-size: 13px;
  }
  .scroll {
    max-height: min(46dvh, 360px);
    overflow: auto;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 14px;
  }
  th,
  td {
    padding: 8px 12px;
    text-align: left;
    vertical-align: top;
  }
  thead th {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
    background: var(--surface-sunken);
  }
  .group th {
    padding-top: 10px;
    font-weight: 600;
    border-top: 1px solid var(--border);
  }
  tbody:first-of-type .group th {
    border-top: 0;
  }
  .target {
    font-family: var(--font-mono);
    font-size: 12px;
    color: var(--ink-muted);
    overflow-wrap: anywhere;
  }
  .value {
    font-weight: 600;
    font-variant-numeric: tabular-nums;
    overflow-wrap: anywhere;
  }
  summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
    min-height: var(--touch-target);
    display: flex;
    align-items: center;
  }
  pre {
    margin: 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
</style>
