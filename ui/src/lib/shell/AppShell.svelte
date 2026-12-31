<!--
  @component
  The frame of every signed-in screen (design system AppShell, boards Main and M-*): sidebar with the six
  navigation groups, top bar with the page title, search, the apply-status slot and the account menu, an
  optional banner under the top bar, then the content.
  - 1180 px and up: full sidebar, which the user can collapse to icons (remembered).
  - 640–1179 px (tablets, iPad portrait and landscape): icons-only sidebar, plus a menu button that opens the
    labelled navigation as a drawer (icon names are otherwise hover-only on touch).
  - Below 640 px: no sidebar; the menu button opens the drawer and search becomes an icon button.
  The content area is a size container named `page`: screens size their grids with `@container page (…)`, so
  the sidebar's width is accounted for.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import { untrack } from 'svelte';
  import { MediaQuery } from 'svelte/reactivity';
  import { t } from '$i18n';
  import SearchBar from '$lib/components/SearchBar.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import AccountMenu from './AccountMenu.svelte';
  import AccountPanel from './AccountPanel.svelte';
  import SideNav from './SideNav.svelte';
  import { apply } from '$lib/apply/apply.svelte';
  import { loadSwitchMode } from '$lib/switch-mode.svelte';
  import { openSearch, searchFieldKey } from './state.svelte';

  interface Props {
    /** Id of the current nav item (highlighted in the sidebar). */
    current?: string;
    title: string;
    /** Short model name next to the logo ("AX3000"). */
    device?: string;
    onLogout: () => void;
    /** Under the top bar: pending changes (#13), lost connection, errors. */
    banner?: Snippet;
    /** Top bar, before the account menu: the apply status (#13). */
    status?: Snippet;
    /** Receives the top-bar heading so the app can move focus to it after navigation. */
    heading?: HTMLElement;
    children: Snippet;
  }

  let { current, title, device, onLogout, banner, status, heading = $bindable(), children }: Props = $props();

  // switch mode (#401): on after sign-in, and after each safe-apply step (it may be what changed).
  $effect(() => {
    void apply.step;
    untrack(() => void loadSwitchMode());
  });

  const COLLAPSE_KEY = 'orbo.sidebar';
  const phone = new MediaQuery('max-width: 639.98px');
  const narrow = new MediaQuery('max-width: 1179.98px');

  function readCollapsed(): boolean {
    try {
      return localStorage.getItem(COLLAPSE_KEY) === 'collapsed';
    } catch {
      return false;
    }
  }
  let userCollapsed = $state(readCollapsed());
  const collapsed = $derived(narrow.current || userCollapsed);

  function toggle() {
    userCollapsed = !userCollapsed;
    try {
      if (userCollapsed) localStorage.setItem(COLLAPSE_KEY, 'collapsed');
      else localStorage.removeItem(COLLAPSE_KEY);
    } catch {
      /* not remembered */
    }
  }

  let drawer: HTMLDialogElement | undefined = $state();
  let drawerOpen = $state(false);

  function openDrawer() {
    if (!drawer) return;
    if (typeof drawer.showModal === 'function') drawer.showModal();
    else drawer.setAttribute('open', '');
    drawerOpen = true;
  }
  function closeDrawer() {
    if (drawer?.open) drawer.close();
    drawerOpen = false;
  }

  // Widening past tablet width with the drawer open: close it.
  $effect(() => {
    if (!narrow.current && drawerOpen) closeDrawer();
  });
</script>

<a class="skip" href="#main" onclick={(e) => (e.preventDefault(), document.getElementById('main')?.focus())}>
  {t('shell.skip')}
</a>

<div class="shell">
  {#if !phone.current}
    <aside class={['side', collapsed && 'collapsed']}>
      <SideNav {current} {device} {collapsed} onToggle={narrow.current ? undefined : toggle} />
    </aside>
  {/if}

  <div class="main">
    <header class="top">
      {#if narrow.current}
        <button
          type="button"
          class="icon-btn"
          aria-expanded={drawerOpen}
          aria-controls="drawer"
          onclick={openDrawer}
        >
          <Icon name="menu" size={22} /><span class="sr-only">{t('shell.openMenu')}</span>
        </button>
      {/if}
      <h1 class="title" tabindex="-1" bind:this={heading}>{title}</h1>
      {#if !phone.current}
        <!-- Opens the search palette (src/lib/search/SearchHost.svelte). -->
        <SearchBar
          class="search"
          readonly
          aria-haspopup="dialog"
          onclick={() => openSearch()}
          onkeydown={searchFieldKey}
        />
      {/if}
      <div class="end">
        <div class="status" data-slot="apply-status">{@render status?.()}</div>
        {#if phone.current}
          <button type="button" class="icon-btn" aria-haspopup="dialog" onclick={() => openSearch()}>
            <Icon name="search" size={22} /><span class="sr-only">{t('search.label')}</span>
          </button>
        {:else}
          <AccountMenu {onLogout} />
        {/if}
      </div>
    </header>
    {@render banner?.()}
    <main id="main" class="content" tabindex="-1">
      {@render children()}
    </main>
  </div>
</div>

<!-- Phone drawer footer: on tablets the account menu stays in the top bar. -->
{#snippet account()}
  <AccountPanel
    onLogout={() => {
      closeDrawer();
      onLogout();
    }}
  />
{/snippet}

{#if narrow.current}
  <dialog
    bind:this={drawer}
    id="drawer"
    class="drawer"
    aria-label={t('shell.nav')}
    onclose={() => (drawerOpen = false)}
    onclick={(e) => e.target === drawer && closeDrawer()}
  >
    <div class="drawer-panel">
      <button type="button" class="icon-btn close" onclick={closeDrawer}>
        <Icon name="close" size={22} /><span class="sr-only">{t('shell.closeMenu')}</span>
      </button>
      <SideNav
        id="drawer-nav"
        {current}
        large
        onNavigate={closeDrawer}
        footer={phone.current ? account : undefined}
      />
    </div>
  </dialog>
{/if}

<style>
  .skip {
    position: absolute;
    left: 8px;
    top: -100px;
    z-index: 100;
    padding: 8px 12px;
    border-radius: var(--radius-md);
    background: var(--accent);
    color: var(--on-accent);
    font-weight: 600;
    text-decoration: none;
  }
  .skip:focus {
    top: 8px;
  }
  /* --demo-h: height of the sticky demo strip above the app (demo build only, else 0). */
  .shell {
    display: flex;
    min-height: calc(100dvh - var(--demo-h, 0px));
    background: var(--bg);
    color: var(--ink);
  }
  .side {
    position: sticky;
    top: var(--demo-h, 0px);
    align-self: flex-start;
    height: calc(100dvh - var(--demo-h, 0px));
    width: var(--sidebar-width);
    flex-shrink: 0;
    border-right: 1px solid var(--border);
  }
  .side.collapsed {
    width: 64px;
  }
  .main {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .top {
    position: sticky;
    top: var(--demo-h, 0px);
    z-index: 30;
    height: var(--topbar-height);
    flex-shrink: 0;
    display: flex;
    align-items: center;
    gap: 16px;
    padding: 0 24px;
    background: var(--surface);
    border-bottom: 1px solid var(--border);
  }
  .title {
    margin: 0;
    min-width: 0;
    font-size: 17px;
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    outline: none;
  }
  .top :global(.search) {
    flex: 1;
    max-width: 520px;
    margin-left: 16px;
  }
  .end {
    margin-left: auto;
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .status:empty {
    display: none;
  }
  .content {
    flex: 1;
    min-width: 0;
    container: page / inline-size;
    padding: 24px;
    display: flex;
    flex-direction: column;
    gap: 16px;
    outline: none;
  }
  .icon-btn {
    width: var(--touch-target);
    height: var(--touch-target);
    flex-shrink: 0;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    color: var(--ink);
    cursor: pointer;
  }
  .icon-btn:hover {
    background: var(--surface-sunken);
  }
  .drawer {
    margin: 0;
    padding: 0;
    border: 0;
    width: min(300px, 86vw);
    max-width: none;
    height: 100dvh;
    max-height: none;
    background: transparent;
    color: var(--ink);
  }
  .drawer::backdrop {
    background: var(--scrim);
  }
  .drawer-panel {
    position: relative;
    height: 100%;
    background: var(--surface);
    box-shadow: var(--shadow-overlay);
  }
  .close {
    position: absolute;
    top: 6px;
    right: 6px;
    z-index: 1;
  }
  @media (max-width: 1179.98px) {
    .top {
      gap: 12px;
      padding-left: 12px;
    }
    .top :global(.search) {
      margin-left: 0;
    }
  }
  @media (max-width: 639.98px) {
    .top {
      gap: 4px;
      padding: 0 6px;
    }
    .title {
      flex: 1;
    }
    .end {
      gap: 4px;
    }
    .content {
      padding: 16px;
      gap: 12px;
    }
  }
</style>
