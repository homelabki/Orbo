// Jump to a setting: `#/wifi?focus=wifi-password` opens the Wi-Fi screen, then scrolls the element with
// id `wifi-password` into view, focuses it (or the first control inside it) and highlights it for two
// seconds. The app handles the `focus` query on every screen (SearchHost); a screen that must first open a
// tab or expand a section can call `revealField()` itself once the field exists.

export const FOCUS_PARAM = 'focus';
export const FLASH_CLASS = 'search-flash';
const FLASH_MS = 2000;

/** App path that opens `route` and reveals `field`. */
export function settingPath(route: string, field?: string): string {
  if (!field) return route;
  return `${route}${route.includes('?') ? '&' : '?'}${FOCUS_PARAM}=${encodeURIComponent(field)}`;
}

const FOCUSABLE = 'input, select, textarea, button, a[href], [tabindex]:not([tabindex="-1"])';

function focusTarget(el: HTMLElement): HTMLElement {
  if (el.matches(FOCUSABLE)) return el;
  return el.querySelector<HTMLElement>(FOCUSABLE) ?? el;
}

/**
 * Wait up to `timeout` ms for the element with this id (the screen may still be loading), then scroll, focus
 * and highlight it. Resolves to false when it never appears.
 */
export function revealField(id: string, { timeout = 3000, doc = document } = {}): Promise<boolean> {
  return new Promise((resolve) => {
    const start = Date.now();
    const tryNow = () => {
      const el = doc.getElementById(id);
      if (el) {
        reveal(el);
        resolve(true);
      } else if (Date.now() - start >= timeout) {
        resolve(false);
      } else {
        setTimeout(tryNow, 50);
      }
    };
    // After the route's own focus handling (it moves focus to the page heading on the next tick).
    setTimeout(tryNow, 0);
  });
}

function reveal(el: HTMLElement) {
  const still = typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches;
  el.scrollIntoView?.({ block: 'center', behavior: still ? 'auto' : 'smooth' });
  const target = focusTarget(el);
  if (target === el && !el.hasAttribute('tabindex')) el.setAttribute('tabindex', '-1');
  target.focus({ preventScroll: true });
  el.classList.add(FLASH_CLASS);
  setTimeout(() => el.classList.remove(FLASH_CLASS), FLASH_MS);
}
