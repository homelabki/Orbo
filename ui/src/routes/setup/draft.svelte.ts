// The setup wizard's draft: what the user has answered so far and the current step.
// Nothing here touches the router; the review step turns the draft into one staged change set.
// Persisted in sessionStorage so a reload keeps the progress (tab-scoped, gone when the tab closes).
import { STEP_IDS, STEPS, type StepId } from './steps';

export const DRAFT_KEY = 'orbo.setup.draft';

export interface Draft {
  current: StepId;
  /** One entry per step, owned by that step. Typed by each step (WizardPlan, #35). */
  sections: Partial<Record<StepId, unknown>>;
  /** switch mode (#401): the switch has radios, so its setup has the Wi-Fi step. */
  radios?: boolean;
}

const fresh = (): Draft => ({ current: 'welcome', sections: {} });

function read(): Draft {
  try {
    const raw = JSON.parse(sessionStorage.getItem(DRAFT_KEY) ?? 'null') as Partial<Draft> | null;
    if (!raw || typeof raw !== 'object') return fresh();
    const current = STEP_IDS.includes(raw.current as StepId) ? (raw.current as StepId) : 'welcome';
    const sections = raw.sections && typeof raw.sections === 'object' ? raw.sections : {};
    return { current, sections, ...(raw.radios ? { radios: true } : {}) };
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

/** The draft. Reactive; change it only through the functions below so it is saved. */
export const wizard: Draft = $state(read());

/**
 * mesh (#250): a satellite has no Local network and Wi-Fi steps (the main router hands out the addresses;
 * its Home Wi-Fi comes with the pairing code); an access point (#345) has no Local network step; a switch (#401)
 * neither, nor an Internet step, and a Wi-Fi step only with radios. A value
 * of its own, changed only when the mode flips, so an edit of the Internet step does not re-render the
 * frame's steps (and remount the step).
 */
const mode = $state({ satellite: '' });
const isSatellite = (sections: Draft['sections']) => {
  const m = (sections.internet as { mode?: string } | undefined)?.mode;
  return m === 'satellite' || m === 'ap' || m === 'switch' ? m : '';
};
mode.satellite = isSatellite(wizard.sections);

/** The wizard's steps, in order. */
export const steps = () =>
  !mode.satellite
    ? STEPS
    : STEPS.filter((s) =>
        s.id === 'wifi'
          ? mode.satellite === 'ap' || (mode.satellite === 'switch' && wizard.radios)
          : s.id !== 'lan' && (s.id !== 'internet' || mode.satellite !== 'switch'),
      );

/**
 * switch mode (#401): what the router says of itself. A switch (or a device that looks like one) starts its setup
 * in switch mode; only on the first step and before an answer, so a choice made here is kept.
 */
export function seedSwitch(s: { switch?: boolean; radios: boolean }): void {
  if (!!wizard.radios !== s.radios) {
    wizard.radios = s.radios;
    save();
  }
  if (s.switch && wizard.current === 'welcome' && !wizard.sections.internet)
    setSection('internet', { mode: 'switch', uplinks: [] });
}

export function setSection(id: StepId, value: unknown): void {
  wizard.sections[id] = value;
  const sat = isSatellite(wizard.sections);
  if (sat !== mode.satellite) mode.satellite = sat;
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
  Object.assign(wizard, fresh(), { radios: undefined });
  mode.satellite = '';
  try {
    sessionStorage.removeItem(DRAFT_KEY);
  } catch {
    // ignore
  }
}

/** Re-read sessionStorage (tests). */
export function reloadDraft(): void {
  Object.assign(wizard, read());
  mode.satellite = isSatellite(wizard.sections);
}
