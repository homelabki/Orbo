// Step registry of the setup wizard (#21). One entry per step, in order; each step is its own lazy chunk in
// `steps/<Id>.svelte`. The step API (props every step receives) is documented in ./README.md.
import type { Component } from 'svelte';
import type { MessageKey } from '$i18n';

export type WizardMode = 'router' | 'meshNode';

export const STEP_IDS = ['welcome', 'admin', 'ports', 'internet', 'lan', 'wifi', 'system', 'review'] as const;
export type StepId = (typeof STEP_IDS)[number];

/** Props the frame passes to every step component. */
export interface StepProps<T = unknown> {
  /** This step's section of the draft; `undefined` until the step first calls `onChange`. */
  draft: T | undefined;
  /** 'router' (main router) or 'meshNode' (satellite of an existing Orbo mesh). */
  mode: WizardMode;
  /** Replace this step's section of the draft (saved to sessionStorage straight away). */
  onChange: (value: T) => void;
  /** Report whether the step's answers are complete; Next stays disabled until `true`. */
  onValid: (valid: boolean) => void;
  /** Switch mode. Mesh node mode hides the steps marked `skipInMeshNode` and updates the count. */
  setMode: (mode: WizardMode) => void;
  /** Jump to another shown step (the review step's "Edit" links). */
  goTo: (id: StepId) => void;
  /**
   * Run `handler` when the user presses Next (or "Apply settings" on the last step) before moving on;
   * resolve `false` to stay. Pass `null` to remove it. Cleared on every step change.
   */
  registerNext: (handler: (() => boolean | Promise<boolean>) | null) => void;
  /**
   * A step with sub-pages (Internet › Dual WAN details, #27): override the heading, the lead and the name
   * after "Next:", and take over Back while it shows another page. `null` restores the step's own.
   * Cleared on every step change.
   */
  setView: (view: StepView | null) => void;
}

/** What a step shows in the frame instead of its registry strings (already translated). */
export interface StepView {
  title?: string;
  lead?: string;
  /** Name in "Next: …" instead of the following step's label. */
  next?: string;
  /** Back stays on this step and calls this instead (back to the step's previous page). */
  back?: () => void;
}

// Each step narrows `T` to its own section type, so the registry cannot name one type for all of them.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
export type StepModule = { default: Component<StepProps<any>> };

export interface StepDef {
  id: StepId;
  /** Name in the stepper and in "Next: …". */
  label: MessageKey;
  /** Page heading and the line under it. */
  title: MessageKey;
  lead: MessageKey;
  load: () => Promise<StepModule>;
  /** Hidden in mesh node mode: the node gets its network from the main router. */
  skipInMeshNode?: boolean;
}

export const STEPS: StepDef[] = [
  {
    id: 'welcome',
    label: 'setup.step.welcome',
    title: 'setup.welcome.title',
    lead: 'setup.welcome.lead',
    load: () => import('./steps/Welcome.svelte'),
  },
  {
    id: 'admin',
    label: 'setup.step.admin',
    title: 'setup.admin.title',
    lead: 'setup.admin.lead',
    load: () => import('./steps/Admin.svelte'),
  },
  {
    id: 'ports',
    label: 'setup.step.ports',
    title: 'setup.ports.title',
    lead: 'setup.ports.lead',
    load: () => import('./steps/Ports.svelte'),
    skipInMeshNode: true,
  },
  {
    id: 'internet',
    label: 'setup.step.internet',
    title: 'setup.internet.title',
    lead: 'setup.internet.lead',
    load: () => import('./steps/Internet.svelte'),
    skipInMeshNode: true,
  },
  {
    id: 'lan',
    label: 'setup.step.lan',
    title: 'setup.lan.title',
    lead: 'setup.lan.lead',
    load: () => import('./steps/Lan.svelte'),
    skipInMeshNode: true,
  },
  {
    id: 'wifi',
    label: 'setup.step.wifi',
    title: 'setup.wifi.title',
    lead: 'setup.wifi.lead',
    load: () => import('./steps/Wifi.svelte'),
  },
  {
    id: 'system',
    label: 'setup.step.system',
    title: 'setup.system.title',
    lead: 'setup.system.lead',
    load: () => import('./steps/System.svelte'),
  },
  {
    id: 'review',
    label: 'setup.step.review',
    title: 'setup.review.title',
    lead: 'setup.review.lead',
    load: () => import('./steps/Review.svelte'),
  },
];

/** The steps shown in `mode`, in order. */
export function activeSteps(mode: WizardMode): StepDef[] {
  return mode === 'meshNode' ? STEPS.filter((s) => !s.skipInMeshNode) : STEPS;
}

/** One cached chunk per step, so going back to a step does not flash the loading state. */
const modules = new Map<StepId, Promise<StepModule>>();
export function loadStep(s: StepDef): Promise<StepModule> {
  let p = modules.get(s.id);
  if (!p) {
    p = s.load();
    modules.set(s.id, p);
    p.catch(() => modules.delete(s.id));
  }
  return p;
}
