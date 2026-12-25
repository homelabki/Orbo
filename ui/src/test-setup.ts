// Shared Vitest setup. Component tests use @testing-library/svelte.

// Answer every media query with "no match" (a wide desktop window). Tests that need another width replace
// window.matchMedia themselves. jsdom has its own matchMedia since 31.1, but it answers for its 1024 px
// window, where the sidebar is collapsed: always replace it.
if (typeof window !== 'undefined') {
  window.matchMedia = (query: string) =>
    ({
      matches: false,
      media: query,
      onchange: null,
      addEventListener: () => {},
      removeEventListener: () => {},
      addListener: () => {},
      removeListener: () => {},
      dispatchEvent: () => false,
    }) as MediaQueryList;
}

export {};
