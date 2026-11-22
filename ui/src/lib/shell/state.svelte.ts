// Shared app-shell state that screens and global features write to.
// - `shell.title`: top-bar title for a screen that is not a nav item (nav items use their label).
// - `search.open`: the search palette (#19) opens from the top-bar search field, the phone search button
//   and Ctrl K / ⌘K. The shell only sets the flag; the palette component reads it.
export const shell = $state({ title: null as string | null });

export const search = $state({ open: false });

export function openSearch(): void {
  search.open = true;
}
