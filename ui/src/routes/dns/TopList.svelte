<!--
  @component
  DNS statistics (#294): one top-10 list (name, count, a bar relative to the first row). Rows can be
  buttons (`onopen`) or carry an action (`action` snippet, e.g. Allow).
-->
<script lang="ts" generics="T">
  import type { Snippet } from 'svelte';
  import { t } from '$i18n';
  import { num } from './model';
  import type { Row } from './insights';

  interface Props {
    title: string;
    meta: string;
    rows: (Row & { item: T })[];
    tone: 'accent' | 'warning' | 'success';
    mono?: boolean;
    onopen?: (item: T) => void;
    openLabel?: (row: Row) => string;
    action?: Snippet<[T]>;
    sub?: Snippet<[T]>;
  }
  let { title, meta, rows, tone, mono = false, onopen, openLabel, action, sub }: Props = $props();
</script>

<section class="list" aria-label={title}>
  <div class="head">
    <h3>{title}</h3>
    <span class="muted">{meta}</span>
  </div>
  {#if !rows.length}
    <p class="muted small">{t('dns.ins.none')}</p>
  {:else}
    <ol>
      {#each rows as r (r.key)}
        <li>
          {#snippet body()}
            <span class="line">
              <span class={['name', mono && 'mono']}>{r.name}</span>
              <span class="count">{num(r.count)}</span>
            </span>
            {#if sub}<span class="sub">{@render sub(r.item)}</span>{/if}
            <span class="track"><span class="fill {tone}" style:width="{r.width}%"></span></span>
          {/snippet}
          {#if onopen}
            <button type="button" class="row" aria-label={openLabel?.(r)} onclick={() => onopen(r.item)}>
              {@render body()}
            </button>
          {:else}
            <div class="row">{@render body()}</div>
          {/if}
          {#if action}<span class="act">{@render action(r.item)}</span>{/if}
        </li>
      {/each}
    </ol>
  {/if}
</section>

<style>
  .list {
    display: flex;
    flex-direction: column;
    gap: 4px;
    min-width: 0;
  }
  .head {
    display: flex;
    align-items: baseline;
    gap: 8px;
    padding: 0 8px 4px;
  }
  h3 {
    margin: 0;
    flex: 1;
    font-size: 14px;
    font-weight: 600;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 12px;
  }
  .small {
    font-size: 13px;
    margin: 0;
    padding: 0 8px;
  }
  ol {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  li {
    display: flex;
    align-items: center;
    gap: 6px;
  }
  .row {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 3px;
    padding: 6px 8px;
    border: 0;
    border-radius: var(--radius-sm, 8px);
    background: transparent;
    font: inherit;
    color: var(--ink);
    text-align: left;
  }
  button.row {
    cursor: pointer;
    min-height: var(--touch-target, 36px);
  }
  button.row:hover {
    background: var(--surface-sunken);
  }
  .line {
    display: flex;
    gap: 8px;
    font-size: 13px;
  }
  .name {
    flex: 1;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .count {
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
  .sub {
    font-size: 12px;
    color: var(--ink-muted);
  }
  .track {
    height: 4px;
    border-radius: 4px;
    background: var(--surface-sunken);
    display: flex;
  }
  .fill {
    border-radius: 4px;
  }
  .fill.accent {
    background: var(--accent);
  }
  .fill.warning {
    background: var(--warning);
  }
  .fill.success {
    background: var(--success);
  }
</style>
