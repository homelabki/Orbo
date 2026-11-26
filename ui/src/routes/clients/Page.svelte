<!--
  @component
  Clients: `#/clients` is the list of every device (#38); `#/clients/<mac>` opens one device (#39).
-->
<script lang="ts">
  import type { PageProps } from '..';
  import ClientList from './ClientList.svelte';
  import ClientDetail from './ClientDetail.svelte';

  let { params }: PageProps = $props();
</script>

{#if params[0]}
  {#key params[0]}<ClientDetail mac={params[0]} />{/key}
{:else}
  <ClientList />
{/if}
