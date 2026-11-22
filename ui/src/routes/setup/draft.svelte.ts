// The setup wizard's draft: what the user has answered so far, the current step and the mode.
// Nothing here touches the router; the review step turns the draft into one staged change set.
// Persisted in sessionStorage so a reload keeps the progress (tab-scoped, gone when the tab closes).
import { STEP_IDS, activeSteps, type StepId, type WizardMode } from './steps';

export const DRAFT_KEY = 'orbo.setup.draft';

export interface Draft {
  mode: WizardMode;
  current: StepId;
  /** One entry per step, owned by that step. Typed by each step (WizardPlan, #35). */
  sections: Partial<Record<StepId, unknown>>;
}

const fresh = (): Draft => ({ mode: 'router', current: 'welcome', sections: {} });

function read(): Draft {
  try {
    const raw = JSON.parse(sessionStorage.getItem(DRAFT_KEY) ?? 'null') as Partial<Draft> | null;
    if (!raw || typeof raw !== 'object') return fresh();
    const mode: WizardMode = raw.mode === 'meshNode' ? 'meshNode' : 'router';
    const current = STEP_IDS.includes(raw.current as StepId) ? (raw.current as StepId) : 'welcome';
    const sections = raw.sections && typeof raw.sections === 'object' ? raw.sections : {};
    return fixCurrent({ mode, current, sections });
  } catch {
    return fresh();
  }
}

function save(): void {
  try {
    sessionStorage.setItem(DRAFT_KEY, JSON.stringify(wizard));
  } catch {
    // Storage full or blocked: the wizard still works, it just forgets on reload.
  }
}

/** A step that the mode skips is never current: move on to the next one that is shown. */
function fixCurrent(d: Draft): Draft {
  const shown = activeSteps(d.mode).map((s) => s.id);
  if (shown.includes(d.current)) return d;
  const after = STEP_IDS.slice(STEP_IDS.indexOf(d.current)).find((id) => shown.includes(id));
  return { ...d, current: after ?? shown[shown.length - 1]! };
}

/** The draft. Reactive; change it only through the functions below so it is saved. */
export const wizard: Draft = $state(read());

/** Steps shown in the current mode, in order. */
export const steps = () => activeSteps(wizard.mode);

export function setSection(id: StepId, value: unknown): void {
  wizard.sections[id] = value;
  save();
}

export function setMode(mode: WizardMode): void {
  wizard.mode = mode;
  wizard.current = fixCurrent({ ...wizard }).current;
  save();
}

export function goTo(id: StepId): void {
  if (!steps().some((s) => s.id === id)) return;
  wizard.current = id;
  save();
}

/** Move by `delta` steps among the shown ones. Returns false at either end. */
export function move(delta: 1 | -1): boolean {
  const shown = steps();
  const next = shown[shown.findIndex((s) => s.id === wizard.current) + delta];
  if (!next) return false;
  goTo(next.id);
  return true;
}

/** Forget the draft: after Skip, after the setup is applied, and when setup is re-run. */
export function resetDraft(): void {
  Object.assign(wizard, fresh());
  try {
    sessionStorage.removeItem(DRAFT_KEY);
  } catch {
    // ignore
  }
}

/** Re-read sessionStorage (tests). */
export function reloadDraft(): void {
  Object.assign(wizard, read());
}
