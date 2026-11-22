// Shared Vitest setup. Component tests use @testing-library/svelte.

// jsdom has no matchMedia: answer every query with "no match" (a wide desktop window). Tests that need
// another width replace window.matchMedia themselves.
if (typeof window !== 'undefined' && !window.matchMedia) {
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
