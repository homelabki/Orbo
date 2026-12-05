// Shared date formatting (#307: one copy instead of one per screen, for the UI budget).

/** Router Unix time as "14 Aug". */
export const dayMonth = (at: number): string =>
  new Date(at * 1000).toLocaleDateString([], { day: 'numeric', month: 'short' });
