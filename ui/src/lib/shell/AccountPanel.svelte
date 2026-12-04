<!--
  @component
  Who is signed in, the theme switch (System / Light / Dark) and Log out. Shown in the top-bar account menu
  on desktop and at the bottom of the phone drawer.
-->
<script lang="ts">
  import { t } from '$i18n';
  import { access, readOnly } from '$lib/access.svelte'; // accounts (#257)
  import type { IconName } from '$lib/icons';
  import { getThemePreference, setThemePreference, type ThemePreference } from '$lib/theme';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';

  interface Props {
    onLogout: () => void;
  }

  let { onLogout }: Props = $props();

  let pref: ThemePreference = $state(getThemePreference());
  const uid = $props.id();

  const THEMES: { value: ThemePreference; icon: IconName }[] = [
    { value: 'system', icon: 'settings' },
    { value: 'light', icon: 'sun' },
    { value: 'dark', icon: 'moon' },
  ];

  function choose(v: ThemePreference) {
    pref = v;
    setThemePreference(v);
  }
</script>

<div class="panel">
  <p class="who">
    <Icon name="user" />{t('shell.signedInAs', { user: access.username })}
    {#if readOnly()}<span class="ro">{t('shell.readOnly')}</span>{/if}
  </p>
  <div class="theme" role="group" aria-labelledby="{uid}-theme">
    <span class="label" id="{uid}-theme">{t('shell.theme')}</span>
    <div class="seg">
      {#each THEMES as th (th.value)}
        <button type="button" aria-pressed={pref === th.value} onclick={() => choose(th.value)}>
          <Icon name={th.icon} />{t(`theme.${th.value}`)}
        </button>
      {/each}
    </div>
  </div>
  <Button variant="danger-quiet" icon="logout" class="logout" onclick={onLogout}>{t('shell.logout')}</Button>
</div>

<style>
  .panel {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .ro {
    color: var(--ink-muted);
  }
  .who {
    margin: 0;
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .theme {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .label {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
  }
  .seg {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 2px;
    padding: 2px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .seg button {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
    min-height: 32px;
    padding: 0 8px;
    border: 0;
    border-radius: calc(var(--radius-md) - 2px);
    background: transparent;
    color: var(--ink-muted);
    font: inherit;
    font-size: 13px;
    font-weight: 500;
    cursor: pointer;
  }
  .seg button:hover {
    color: var(--ink);
  }
  .seg button[aria-pressed='true'] {
    background: var(--surface);
    color: var(--ink);
    font-weight: 600;
    box-shadow: var(--shadow-1);
  }
  .panel :global(.logout) {
    width: 100%;
  }
  @media (pointer: coarse) {
    .seg button {
      min-height: var(--touch-target);
    }
  }
</style>
