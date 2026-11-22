<!--
  @component
  A titled surface for one topic (Internet, Ports, Top clients). The title is a noun. Do not nest cards;
  inside a card use Stat wells or rows separated by `border`.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';

  interface Props {
    title?: string;
    meta?: string;
    action?: Snippet;
    as?: 'section' | 'article' | 'div' | 'aside';
    class?: string;
    children?: Snippet;
  }

  let { title, meta, action, as = 'section', class: cls, children }: Props = $props();

  const uid = $props.id();
</script>

<svelte:element this={as} class={['card', cls]} aria-labelledby={title ? `${uid}-title` : undefined}>
  {#if title || action}
    <div class="head">
      {#if title}<h2 id="{uid}-title" class="title">{title}</h2>{/if}
      {#if meta}<span class="meta">{meta}</span>{/if}
      {#if action}<div class="action">{@render action()}</div>{/if}
    </div>
  {/if}
  {@render children?.()}
</svelte:element>

<style>
  .card {
    display: flex;
    flex-direction: column;
    gap: var(--space-3);
    padding: var(--space-5);
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    min-width: 0;
    color: var(--ink);
  }
  .head {
    display: flex;
    align-items: center;
    gap: var(--space-2);
    min-height: 22px;
  }
  .title {
    margin: 0;
    font-size: 15px;
    line-height: 22px;
    font-weight: 600;
  }
  .meta {
    color: var(--ink-muted);
  }
  .action {
    margin-left: auto;
  }
  @media (max-width: 639px) {
    .card {
      padding: var(--space-4);
    }
  }
</style>
