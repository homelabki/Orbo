<!--
  @component
  The top-bar apply status (shell `status` slot), wired to the app-wide store: opens the review while changes
  are pending, moves to Keep changes during the countdown.
-->
<script lang="ts">
  import { apply as globalStore, type ApplyStore } from './apply.svelte';
  import ApplyStatusPill from './ApplyStatusPill.svelte';

  let { store = globalStore }: { store?: ApplyStore } = $props();

  function onclick() {
    if (store.pending > 0 && !store.active) store.openReview();
    else {
      const keep = document.querySelector<HTMLElement>('[data-apply-keep]');
      keep?.scrollIntoView({ block: 'nearest' });
      keep?.focus();
    }
  }
</script>

<ApplyStatusPill
  state={store.busy === 'apply' ? 'applying' : store.state}
  pending={store.pending}
  secondsLeft={store.secondsLeft}
  {onclick}
/>
