# Screenshots

The README's hero and grid are PNGs in `docs/assets/screenshots/`, rendered by Playwright from the
demo build (mock backend, the "Orbo Home" demo data) in the light and the dark theme:

| File | Screen | Viewport |
| --- | --- | --- |
| `dashboard-{light,dark}.png` | Dashboard (hero) | 1440 × 900 |
| `wizard-ports-{light,dark}.png` | Setup wizard, step 3 Port roles | 1440 × 900 |
| `clients-{light,dark}.png` | Clients | 1440 × 900 |
| `wifi-{light,dark}.png` | Wi-Fi | 1440 × 900 |
| `vpn-{light,dark}.png` | VPN | 1440 × 900 |
| `mobile-dashboard-{light,dark}.png` | Dashboard on a phone | Pixel 7 |

## Regenerate

```sh
cd ui
npm run screenshots          # builds the demo, starts a preview server, writes the PNGs
ORBO_E2E_PORT=4350 npm run screenshots   # on another port
```

The script is `ui/screenshots/readme.shots.ts` with its own config
(`ui/playwright.screenshots.config.ts`), so `npm run e2e` does not run it. Add a screen there, not by
hand: every image must come from the script so they all match.

## When

Regenerate and commit them as part of every release (step 2 of
[Cutting a release](ci.md#cutting-a-release)), and in any PR that visibly changes one of these
screens. They are not compared in CI: fonts come from the system, so pixels differ between
machines.
