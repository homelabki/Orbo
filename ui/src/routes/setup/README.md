# Setup wizard (`#/setup`)

Full-screen wizard (no app shell). Runs on first access and can be re-run at any time. Nothing touches the
router before the review step: the steps only fill a draft, and the review step stages it through safe apply.

| File                     | What it is                                                                                                    |
| ------------------------ | ------------------------------------------------------------------------------------------------------------- |
| `Screen.svelte`          | The frame: header (logo, Skip), stepper (vertical; a bar on phones), current step, Back/Next.                 |
| `steps.ts`               | Step registry, in order: `id`, `label` / `title` / `lead` keys, `load()`, `skipInMeshNode`, `onlyInMeshNode`. |
| `steps/<Id>.svelte`      | One component per step: Welcome, Admin, Ports, Internet, Mesh (mesh node only), Lan, Wifi, System, Review.    |
| `draft.svelte.ts`        | The draft (`mode`, `current`, `sections`), saved to sessionStorage so a reload keeps the progress.            |
| `status.ts`              | `setupStatus()`, the first-access redirect, `SETUP_PATH` and `rerunSetup()`.                                  |
| `search.ts`              | "Re-run setup" in the global search.                                                                          |
| `StepPlaceholder.svelte` | Body of the steps that are not built yet.                                                                     |

## Step API

Each step is self-contained: replace exactly one `steps/<Id>.svelte`. The frame renders the step's heading
and lead (`title` / `lead` in `steps.ts`, strings in `en.json` under `setup.<id>.*`) and the footer; the step
renders only its body. Props (`StepProps<T>` from `steps.ts`, `T` is the type of the step's own section):

| Prop                    | Type                                                       | Use                                                                                                                                         |
| ----------------------- | ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `draft`                 | `T \| undefined`                                           | This step's section of the draft. `undefined` the first time: start from the router's current values or the defaults.                       |
| `onChange(value)`       | `(value: T) => void`                                       | Replace the step's section (saved straight away). Call it on every edit so a reload keeps it.                                               |
| `onValid(valid)`        | `(valid: boolean) => void`                                 | Next stays disabled until the step reports `true`. Report from an `$effect` so it follows the answers; a remounted step reports again.      |
| `mode`                  | `'router' \| 'meshNode'`                                   | Mesh node mode hides the steps with `skipInMeshNode` (Port roles, Internet, LAN, Wi-Fi), shows Join a mesh (`onlyInMeshNode`): 8 → 5 steps. |
| `setMode(mode)`         | `(mode) => void`                                           | Change the mode (the Welcome placeholder asks for it today).                                                                                |
| `goTo(id)`              | `(id: StepId) => void`                                     | Jump to a shown step (the review step's Edit buttons).                                                                                      |
| `registerNext(handler)` | `(h: (() => boolean \| Promise<boolean>) \| null) => void` | Run `h` when Next is pressed, before moving on; resolve `false` to stay (show errors). Cleared on every step change.                        |

```svelte
<script lang="ts">
  import type { StepProps } from '../steps';
  interface Lan {
    address: string;
  }
  let { draft, onChange, onValid }: StepProps<Lan> = $props();
  const value = $derived(draft ?? { address: '192.168.1.1' });
  $effect(() => onValid(/^\d+\.\d+\.\d+\.\d+$/.test(value.address)));
</script>
```

- The review step reads the whole draft with `wizard.sections` from `draft.svelte.ts` (read only).
- The last step's button is "Apply settings". It stays disabled until the review step calls `registerNext`;
  the handler stages and applies the plan (safe apply). When it resolves `true`, the frame clears the draft
  and goes to the dashboard; a step that needs another screen (reconnect) can `navigate()` itself instead.
- Keep `sections` JSON-serialisable. The draft lives in this tab's sessionStorage and is cleared on Skip,
  on finish and when setup is re-run.
- Step strings go in `en.json` as `setup.<id>.*`.
- Mesh node mode: the `mesh` step (Join a mesh, #29) takes the place of Port roles, Internet, LAN and Wi-Fi.
  Its section is the plan's `WizardMesh` (`mode: 'node'`, `mesh_id`, `ticket`, `backhaul`); the router
  sends only `admin`, `system` and `mesh` for a node. `orbo.wizard` reports `mesh.*` issues with
  `step: 'internet'`: show them on the `mesh` step in this mode.

## First access, Skip and re-run

- After sign-in, `App.svelte` calls `redirectIfUnconfigured()`: an unconfigured router goes to `#/setup`.
- Skip ("Skip, keep current configuration", "Skip" on phones) shows only when the router is configured;
  it clears the draft and goes to the dashboard.
- `setupStatus()` reads `orbo.wizard status` (`backend.wizard.status()`): a fresh install (no root password,
  wizard never ran) is not configured. When the call fails, nobody is redirected and Skip stays hidden.
- Re-run from anywhere (Settings): `import { rerunSetup } from '../setup/status'` and call it (clears the
  draft, opens step 1), or link to `href(SETUP_PATH)` (`#/setup`, resumes a draft in progress). The global
  search has a "Re-run setup" action.
