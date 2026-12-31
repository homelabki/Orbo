<!--
  @component
  From × To table of the firewall zones: allowed (a forwarding), blocked, forwards only (port forwards),
  some rules (custom ACCEPT rules). Read-only; "Change zone rules" edits it.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import { cellState, type CellState, type Matrix } from './model';

  let { matrix }: { matrix: Matrix } = $props();

  const TONE: Record<CellState, 'success' | 'danger' | 'neutral' | 'warning'> = {
    allowed: 'success',
    blocked: 'danger',
    forwards: 'neutral',
    partial: 'warning',
  };
</script>

<!-- Scrolls sideways on a phone: focusable so the keyboard can scroll it (#71). -->
<!-- svelte-ignore a11y_no_noninteractive_tabindex -->
<div class="wrap" tabindex="0" role="region" aria-label={t('firewall.matrix.caption')}>
  <table>
    <caption class="sr-only">{t('firewall.matrix.caption')}</caption>
    <thead>
      <tr>
        <th scope="col">{t('firewall.matrix.from')}</th>
        {#each matrix.cols as c (c.name)}<th scope="col">{c.label}</th>{/each}
      </tr>
    </thead>
    <tbody>
      {#each matrix.rows as r (r.name)}
        <tr>
          <th scope="row"><RoleTag role={r.role}>{r.label}</RoleTag></th>
          {#each matrix.cols as c (c.name)}
            <td>
              {#if r.name === c.name}
                <span class="muted" aria-hidden="true">—</span><span class="sr-only">
                  {t('firewall.cell.same')}
                </span>
              {:else}
                {const s = $derived(cellState(matrix.get(r.name, c.name)))}
                <Badge tone={TONE[s]} dot={false}>{t(`firewall.cell.${s}`)}</Badge>
              {/if}
            </td>
          {/each}
        </tr>
      {/each}
    </tbody>
  </table>
</div>

<style>
  .wrap {
    /* Contains the cells' absolutely positioned sr-only text, which would otherwise widen the page. */
    position: relative;
    min-width: 0;
    max-width: 100%;
    overflow-x: auto;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  th,
  td {
    padding: 8px 6px;
    text-align: left;
    border-bottom: 1px solid var(--border);
    white-space: nowrap;
  }
  tbody tr:last-child > * {
    border-bottom: 0;
  }
  thead th {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
    background: var(--surface-sunken);
  }
  tbody th {
    background: var(--surface);
    font-weight: 400;
  }
  .muted {
    color: var(--ink-muted);
  }
</style>
