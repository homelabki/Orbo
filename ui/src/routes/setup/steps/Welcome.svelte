<!-- Placeholder: replaced by its own issue (detected device, restore from backup). See ../README.md for the step API. -->
<script lang="ts">
  import type { StepProps } from '../steps';
  import StepPlaceholder from '../StepPlaceholder.svelte';

  let { onValid }: StepProps = $props();

  $effect(() => onValid(true));
</script>

<StepPlaceholder icon="internet" />
