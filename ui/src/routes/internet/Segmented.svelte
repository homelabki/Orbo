<!--
  @component
  A two-to-four option switch (radio group) on one line, the choice in ink: the lib Segmented with
  `plain` (one component for both, so the bundle carries it once).
-->
<script lang="ts" generics="V extends string">
  import Seg from '$lib/components/Segmented.svelte';

  interface Props {
    label: string;
    options: { value: V; label: string }[];
    value: V;
    onchange?: (v: V) => void;
    id?: string;
  }

  let { value = $bindable(), ...rest }: Props = $props();
</script>

<Seg bind:value {...rest} plain />
