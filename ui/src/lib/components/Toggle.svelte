<!--
  @component
  An on/off switch (a real checkbox with role="switch") with a label naming the feature and an optional
  one-line description. The whole row is the hit area (at least 44 px tall).
-->
<script lang="ts">
  import type { HTMLInputAttributes } from 'svelte/elements';
  import Switch from './Switch.svelte';

  interface Props extends Omit<HTMLInputAttributes, 'class' | 'size' | 'type'> {
    label: string;
    description?: string;
    checked?: boolean;
    /** accounts (#257): see Switch. */
    readonlyOk?: boolean;
    size?: 'md' | 'lg';
    class?: string;
  }

  let { label, description, checked = $bindable(false), size = 'md', class: cls, ...rest }: Props = $props();

  const uid = $props.id();
</script>

<label class={['toggle', cls]}>
  <span class="text">
    <span id="{uid}-label">{label}</span>
    {#if description}<span id="{uid}-desc" class="desc">{description}</span>{/if}
  </span>
  <Switch
    bind:checked
    {size}
    aria-labelledby="{uid}-label"
    aria-describedby={description ? `${uid}-desc` : undefined}
    {...rest}
  />
</label>

<style>
  .toggle {
    display: flex;
    align-items: center;
    gap: var(--space-3);
    cursor: pointer;
    min-height: var(--touch-target);
  }
  .toggle:has(:global(input:disabled)) {
    cursor: not-allowed;
    opacity: 0.5;
  }
  .text {
    flex: 1;
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .desc {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
</style>
