// Shared app-shell state that screens and global features write to.
// - `shell.title`: top-bar title for a screen that is not a nav item (nav items use their label).
// - `search.open`: the search palette (src/lib/search) opens from the top-bar search field, the phone search
//   button and Ctrl K / ⌘K. The shell only sets the flag; the palette reads it. `search.query` is the text
//   it starts with (typing into the top-bar field opens the palette with that character).
export const shell = $state({ title: null as string | null });

export const search = $state({ open: false, query: '' });

export function openSearch(query = ''): void {
  search.query = query;
  search.open = true;
}

/**
 * Keys on the (read-only) top-bar search field: Enter, Space, ↓ or a printable character open the palette.
 * Tabbing onto the field does not, so focus can come back to it when the palette closes.
 */
export function searchFieldKey(e: KeyboardEvent): void {
  if (e.ctrlKey || e.metaKey || e.altKey) return;
  const printable = e.key.length === 1 && e.key !== ' ';
  if (printable || e.key === 'Enter' || e.key === ' ' || e.key === 'ArrowDown') {
    e.preventDefault();
    openSearch(printable ? e.key : '');
  }
}
