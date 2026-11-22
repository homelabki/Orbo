<!--
  @component
  Always mounted in the signed-in app (tiny): the Ctrl K / ⌘K and "/" shortcuts, the lazy-loaded search
  palette (its chunk is fetched the first time search opens), and jump-to-setting: `?focus=<field id>` on any
  screen scrolls to that field, focuses it and highlights it for two seconds (see focus.ts).
-->
<script lang="ts">
  import { untrack, type Component } from 'svelte';
  import { navigate, route } from '$lib/router.svelte';
  import { openSearch, search } from '$lib/shell/state.svelte';
  import { FOCUS_PARAM, revealField } from './focus';

  let Palette: Component | null = $state(null);
  let loading = false;

  $effect(() => {
    if (!search.open || Palette || loading) return;
    loading = true;
    import('./SearchPalette.svelte').then(
      (m) => (Palette = m.default),
      () => {
        // Offline or a new version replaced the chunk: close instead of a dead overlay.
        loading = false;
        search.open = false;
      },
    );
  });

  function typing(el: EventTarget | null): boolean {
    return (
      el instanceof HTMLElement &&
      (el.isContentEditable || el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT')
    );
  }

  /** Another dialog (a confirm Modal) owns the page: leave it alone. */
  function otherDialog(): boolean {
    return document.querySelector('[aria-modal="true"]') !== null;
  }

  function onkeydown(e: KeyboardEvent) {
    if (e.defaultPrevented || e.isComposing) return;
    if ((e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'k') {
      if (otherDialog()) return;
      e.preventDefault();
      if (search.open) search.open = false;
      else openSearch();
    } else if (e.key === '/' && !e.ctrlKey && !e.metaKey && !e.altKey && !search.open) {
      if (typing(e.target) || otherDialog()) return;
      e.preventDefault();
      openSearch();
    }
  }

  // Jump to a setting: reveal `?focus=<id>`, then drop the parameter so a reload does not repeat it.
  $effect(() => {
    const field = route.query.get(FOCUS_PARAM);
    if (!field) return;
    untrack(() => {
      const path = route.path;
      // A local copy, not state.
      // eslint-disable-next-line svelte/prefer-svelte-reactivity
      const rest = new URLSearchParams(route.query);
      rest.delete(FOCUS_PARAM);
      void revealField(field).then(() => {
        if (route.path !== path || route.query.get(FOCUS_PARAM) !== field) return;
        const q = rest.toString();
        navigate(q ? `${path}?${q}` : path, { replace: true });
      });
    });
  });
</script>

<svelte:window {onkeydown} />

{#if Palette}<Palette />{/if}

<style>
  /* The field a search result points at, for two seconds. Reduced motion keeps the outline, not the pulse. */
  :global(.search-flash) {
    outline: 2px solid var(--accent);
    outline-offset: 4px;
    border-radius: var(--radius-md);
    animation: search-flash 2s ease-out;
  }
  @keyframes -global-search-flash {
    from {
      box-shadow: 0 0 0 8px var(--accent-tint);
    }
    to {
      box-shadow: 0 0 0 0 transparent;
    }
  }
</style>
