<!--
  @component
  What a list or panel shows when it has nothing yet: why, in plain words, and the first action to take.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import type { IconName } from '$lib/icons';
  import Icon from './Icon.svelte';

  interface Props {
    title: string;
    body?: string;
    icon?: IconName;
    action?: Snippet;
    class?: string;
  }

  let { title, body, icon = 'info', action, class: cls }: Props = $props();
</script>

<div class={['empty', cls]}>
  <span class="ico"><Icon name={icon} size={26} /></span>
  <h3 class="title">{title}</h3>
  {#if body}<p class="body">{body}</p>{/if}
  {@render action?.()}
</div>

<style>
  .empty {
    display: flex;
    flex-direction: column;
    align-items: center;
    text-align: center;
    gap: 10px;
    padding: 40px 24px;
  }
  .ico {
    width: 56px;
    height: 56px;
    border-radius: 18px;
    background: var(--accent-tint);
    color: var(--accent-ink);
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .title {
    margin: 0;
    font-size: 16px;
    line-height: 24px;
    font-weight: 600;
  }
  .body {
    margin: 0;
    max-width: 360px;
    color: var(--ink-muted);
  }
</style>
