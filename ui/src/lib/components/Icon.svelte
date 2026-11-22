<!--
  @component
  An Orbo stroke icon in currentColor. Decorative unless `label` is set (then it is an image with that name).
  Icons sit beside a text label; an icon-only button needs its own accessible name.
-->
<script lang="ts">
  import { ICONS, type IconName } from '$lib/icons';

  interface Props {
    name: IconName;
    size?: number;
    strokeWidth?: number;
    label?: string;
    class?: string;
  }

  let { name, size = 16, strokeWidth = 1.8, label, class: cls }: Props = $props();
</script>

<svg
  class={['icon', cls]}
  width={size}
  height={size}
  viewBox="0 0 24 24"
  fill="none"
  stroke="currentColor"
  stroke-width={strokeWidth}
  stroke-linecap="round"
  stroke-linejoin="round"
  role={label ? 'img' : undefined}
  aria-label={label}
  aria-hidden={label ? undefined : 'true'}
  focusable="false"
>
  <path d={ICONS[name]} />
</svg>

<style>
  .icon {
    flex-shrink: 0;
    display: inline-block;
    vertical-align: middle;
  }
</style>
