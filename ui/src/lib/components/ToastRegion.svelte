<!--
  @component
  Mount once in the app. Shows queued toasts bottom-right (bottom-center on phones) in a polite live region.
-->
<script lang="ts">
  import { t } from '$i18n';
  import { dismissToast, toasts } from '$lib/toast.svelte';
  import Toast from './Toast.svelte';
</script>

<div class="region" role="region" aria-label={t('toast.region')} aria-live="polite">
  {#each toasts as item (item.id)}
    <Toast
      title={item.title}
      body={item.body}
      tone={item.tone}
      role={null}
      onDismiss={() => dismissToast(item.id)}
    />
  {/each}
</div>

<style>
  .region {
    position: fixed;
    right: var(--space-6);
    bottom: var(--space-6);
    z-index: 60;
    display: flex;
    flex-direction: column;
    align-items: flex-end;
    gap: var(--space-2);
    pointer-events: none;
  }
  .region > :global(*) {
    pointer-events: auto;
  }
  @media (max-width: 639px) {
    .region {
      left: var(--space-4);
      right: var(--space-4);
      bottom: var(--space-4);
      align-items: center;
    }
  }
</style>
