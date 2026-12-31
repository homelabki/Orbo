<!--
  @component
  The colored label of a port or network role (WAN, WAN2, LAN, Guest, IoT, TV, Trunk, Off). Pass children to override
  the label, for example "VLAN 30". The text is always shown; color is never the only signal.
-->
<script lang="ts" module>
  export type Role = 'wan' | 'wan2' | 'lan' | 'guest' | 'iot' | 'tv' | 'trunk' | 'off';
</script>

<script lang="ts">
  import type { Snippet } from 'svelte';
  import { t } from '$i18n';

  interface Props {
    role?: Role;
    class?: string;
    children?: Snippet;
  }

  let { role = 'lan', class: cls, children }: Props = $props();
</script>

<span class={['role', role, cls]}>
  {#if children}{@render children()}{:else}{t(`role.${role}`)}{/if}
</span>

<style>
  .role {
    display: inline-flex;
    align-items: center;
    height: 20px;
    padding: 0 7px;
    border-radius: var(--radius-sm);
    font-size: 11px;
    font-weight: 700;
    line-height: 16px;
    letter-spacing: 0.02em;
    color: var(--on-role);
    white-space: nowrap;
  }
  /* A trunk leads to the main router (switch mode, which has no WAN): the same color. */
  .trunk,
  .wan {
    background: var(--role-wan);
  }
  .wan2 {
    background: var(--role-wan2);
  }
  .lan {
    background: var(--role-lan);
  }
  .guest {
    background: var(--role-guest);
  }
  .iot {
    background: var(--role-iot);
  }
  .tv {
    background: var(--role-tv);
  }
  .off {
    background: var(--role-off);
  }
</style>
