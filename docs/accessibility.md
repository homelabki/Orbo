# Accessibility

Orbo targets WCAG 2.1 AA in both themes, from a 360 px phone to a desktop.

## What is checked automatically

`ui/e2e/a11y.spec.ts` runs [axe-core](https://github.com/dequelabs/axe-core) (rules tagged
`wcag2a`, `wcag2aa`, `wcag21a`, `wcag21aa`) on the demo build, with reduced motion on:

- every screen of the sidebar, a client's detail page, the sign-in screen and each setup wizard
  step, in the light and the dark theme;
- the component gallery (`?gallery`), which renders every component and state in both themes side by
  side;
- a confirmation dialog and the search palette;
- the dashboard at phone width.

A violation fails the e2e job and prints the rule, the element and the measured contrast. axe is a
dev dependency only (`@axe-core/playwright`); nothing of it ships to the router.

## Rules the code follows

- **Contrast** comes from the tokens (`ui/src/lib/tokens/tokens.json`): text pairs are at least
  4.5:1, large text, icons and control borders at least 3:1, in both themes. Do not lower contrast with
  `opacity` on text; use `--ink-muted`.
- **Names**: every control has a visible label or an `aria-label` from `en.json`; icons that carry
  meaning have a name, decorative ones are `aria-hidden`. The port panel, charts and the topology map
  have text alternatives (port role, speed and "you are connected here"; chart summaries).
- **Keyboard**: everything works with Tab, Shift+Tab, Enter, Space, the arrow keys in radio groups
  and menus, and Escape in dialogs. A skip link jumps to the content. Dialogs trap focus and give it
  back on close. A region that scrolls sideways (the firewall matrix, the advanced UCI text) is
  focusable so the keyboard can scroll it.
- **Focus** is always visible: `--focus-ring`, 2 px, never removed without a replacement.
- **Links inside a sentence** are underlined, not told apart by colour alone.
- **Touch targets** are at least 44 px (`--touch-target`) on coarse pointers.
- **Reduced motion**: `prefers-reduced-motion: reduce` turns animations and transitions off
  (`ui/src/app.css`) and scrolling jumps instead of gliding.

## Manual checks

Before a release, walk the setup wizard, the dashboard, a client and a safe apply with VoiceOver
(macOS Safari) and NVDA (Windows Firefox), and at 200 % zoom. Report problems with the
`area:ui` label.
