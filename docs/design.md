# Design

The validated designs are the source of truth for the UI. They live in Claude Design (private to the maintainers):

- **Screens canvas** (38 boards): https://claude.ai/artifact/F3xYHS4LEcNFomcidSBYs9
- **Design system** (tokens, 25 components, icons, logo, brand book): https://claude.ai/artifact/DRp41b8ACUCtjEqaN9RAhN
- Phase 1 directions, brief, logo concepts: https://claude.ai/artifact/QbBcke1t251gLx3hgc6cXk

Link a board directly with `#artboard-<Name>`, for example `…/F3xYHS4LEcNFomcidSBYs9#artboard-Clients`.

## Boards

| Page | Boards |
| --- | --- |
| Overview & Clients | `Main` (Dashboard), `Topology`, `Clients`, `ClientDetail` |
| Setup wizard & login | `W1-Welcome`, `W2-Password`, `W3-PortRoles`, `W4-Internet`, `W4b-DualWan`, `W4c-MeshNode`, `W5-LAN`, `W6-WiFi`, `W7-System`, `W8-Review`, `W8b-Reconnect`, `Login` |
| Network | `Internet`, `LAN`, `WiFi`, `Mesh` |
| Security | `Firewall`, `VPN`, `DNS`, `Parental` |
| Insights & System | `Traffic`, `QoS`, `Logs`, `Settings`, `Maintenance`, `Packages` |
| Search, apply & states | `Search`, `ApplyFlow`, `States`, `DashboardDark` |
| Mobile 360 px | `M-Dashboard`, `M-Wizard`, `M-Clients`, `M-WiFi` |

## Rules carried into code

- Tokens come from the design system's `tokens.json` (light and dark); the UI generates CSS variables and a Tailwind theme from it. Component names and props follow the design system's `index.d.ts`.
- System font stack only; 40 stroke icons in `currentColor`; no emoji.
- Voice: status as a sentence, buttons say what happens, errors explain the fix, sentence case.
- WCAG AA: 4.5:1 text in both themes, 3:1 for borders and focus rings, 44 px touch targets, color never the only signal.
