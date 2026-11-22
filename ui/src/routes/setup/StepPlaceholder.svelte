<!--
  Stand-in body for a step that is not built yet (each step is replaced by its own issue). Lets the user go on.
-->
<script lang="ts">
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Icon from '$lib/components/Icon.svelte';

  let { icon = 'settings' }: { icon?: IconName } = $props();
</script>

<section class="panel">
  <span class="ico"><Icon name={icon} size={22} /></span>
  <p>{t('setup.placeholder')}</p>
</section>

<style>
  .panel {
    display: flex;
    align-items: center;
    gap: 14px;
    padding: 20px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
  .ico {
    width: 44px;
    height: 44px;
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    color: var(--ink);
  }
  p {
    margin: 0;
    font-size: 14px;
    color: var(--ink-muted);
  }
</style>
