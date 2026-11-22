<!--
  @component
  A pulsing placeholder shaped like the content that is loading (`width`/`height`/`radius`, or `lines` for text).
  Hidden from assistive tech; set `announce` on one skeleton per region to say "Loading…" to screen readers.
  The pulse stops when the user prefers reduced motion.
-->
<script lang="ts">
  import { t } from '$i18n';

  interface Props {
    width?: string;
    height?: string;
    radius?: string;
    lines?: number;
    announce?: boolean;
    class?: string;
  }

  let { width = '100%', height = '16px', radius, lines, announce = false, class: cls }: Props = $props();
</script>

{#if lines}
  <span class={['stack', cls]}>
    {#each { length: lines }, i (i)}
      <span class="skel" aria-hidden="true" style:height="12px" style:width={i === lines - 1 ? '60%' : '100%'}
      ></span>
    {/each}
  </span>
{:else}
  <span class={['skel', cls]} aria-hidden="true" style:width style:height style:border-radius={radius}></span>
{/if}
{#if announce}<span class="sr-only" role="status">{t('common.loading')}</span>{/if}

<style>
  .stack {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .skel {
    display: block;
    background: var(--surface-sunken);
    border-radius: var(--radius-sm);
    animation: pulse 1.4s ease-in-out infinite;
  }
  @keyframes pulse {
    50% {
      opacity: 0.55;
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .skel {
      animation: none;
    }
  }
</style>
