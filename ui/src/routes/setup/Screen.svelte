<!--
  The setup wizard (#21), full screen at #/setup: header (logo, Skip), stepper (vertical; a bar on phones),
  the current step, and the Back / Next footer. Steps live in ./steps (registry: ./steps.ts, API: ./README.md).
  Nothing is applied before the review step; the draft survives a reload (./draft.svelte.ts).
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { backend } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import { route } from '$lib/router.svelte';
  import { shell } from '$lib/shell/state.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import Stepper from '$lib/components/Stepper.svelte';
  import { goTo, move, seedSwitch, setSection, steps, wizard } from './draft.svelte';
  import { toDashboard } from './leave';
  import { onSetupFinished, setupStatus } from './status';
  import { loadStep, type StepDef, type StepId, type StepView } from './steps';
  import { isRestoring } from './welcome/restore';

  const PHONE = '(max-width: 639.98px)';

  let phone = $state(typeof matchMedia === 'function' && matchMedia(PHONE).matches);
  let configured = $state(false);
  let busy = $state(false);
  /** Validity reported by each step, by id; a step is incomplete until it says otherwise. */
  let valid: Partial<Record<StepId, boolean>> = $state({});
  let nextHandler: (() => boolean | Promise<boolean>) | null = null;
  let hasNextHandler = $state(false);
  let heading: HTMLHeadingElement | undefined = $state();
  /** The current step's sub-page, when it shows one (`setView`). */
  let view: StepView | null = $state(null);

  const shown = $derived(steps());
  const index = $derived(
    Math.max(
      0,
      shown.findIndex((s) => s.id === wizard.current),
    ),
  );
  const step = $derived(shown[index]!);
  const following = $derived(shown[index + 1]);
  const last = $derived(!following);
  const canNext = $derived(!busy && valid[step.id] === true && (!last || hasNextHandler));

  // Read the status on each entry to #/setup (the screen stays mounted across hash changes) and after
  // the review step finishes the setup, so Skip shows right away (#133).
  $effect(() => {
    void route.path;
    void route.query;
    untrack(() => {
      void setupStatus()
        .then((s) => {
          configured = s.configured;
          seedSwitch({ switch: s.switch, radios: !!s.radios }); // switch mode (#401)
        })
        .catch(() => (configured = false));
    });
  });

  onMount(() => {
    const stop = onSetupFinished((s) => (configured = s.configured));
    if (typeof matchMedia !== 'function') return stop;
    const mq = matchMedia(PHONE);
    const onChange = () => (phone = mq.matches);
    mq.addEventListener('change', onChange);
    return () => {
      stop();
      mq.removeEventListener('change', onChange);
    };
  });

  // Changes wait for Keep (a reload during the countdown, or this page opened on the router's new address):
  // the wizard has no app shell, so the review step shows the countdown and Keep / Revert. A backup restored
  // from the Welcome step keeps its countdown there.
  $effect(() => {
    if (apply.state === 'confirming' && !apply.foreign && !isRestoring(wizard.sections.welcome))
      untrack(() => goTo('review'));
  });

  // reconnect token (#237): kept from the reconnect banner before signing in at the new address, so the
  // wizard has not finished yet: the review step finishes it (Review.svelte › load).
  $effect(() => {
    if (apply.state === 'idle' && apply.status?.last?.outcome === 'kept' && wizard.current !== 'review')
      untrack(() => void backend.wizard.status().then((s) => s.ok && s.data.pending && goTo('review')));
  });

  $effect(() => {
    shell.title = t('setup.docTitle', { step: t(step.label) });
  });

  // A new step: forget the previous step's Next handler, scroll to the top and announce the new heading.
  let firstStep = true;
  $effect.pre(() => {
    void step.id;
    nextHandler = null;
    hasNextHandler = false;
    view = null;
    if (firstStep) {
      firstStep = false;
      return;
    }
    void tick().then(() => {
      window.scrollTo(0, 0);
      heading?.focus();
    });
  });

  // A sub-page (another heading): same as a new step for the scroll position and the screen reader.
  function showView(v: StepView | null) {
    const page = v?.title !== view?.title;
    view = v;
    if (page)
      void tick().then(() => {
        window.scrollTo(0, 0);
        heading?.focus();
      });
  }

  function back() {
    if (view?.back) view.back();
    else move(-1);
  }

  async function next() {
    if (!canNext) return;
    busy = true;
    try {
      if (nextHandler && !(await nextHandler())) return;
      if (!move(1)) {
        // The last step finished (the review step applied the setup): back to the dashboard.
        toDashboard();
      }
    } finally {
      busy = false;
    }
  }

  const stepProps = (s: StepDef) => ({
    draft: wizard.sections[s.id],
    onChange: (value: unknown) => setSection(s.id, value),
    onValid: (ok: boolean) => (valid[s.id] = ok),
    goTo,
    registerNext: (h: (() => boolean | Promise<boolean>) | null) => {
      if (wizard.current !== s.id) return;
      nextHandler = h;
      hasNextHandler = h !== null;
    },
    setView: (v: StepView | null) => {
      if (wizard.current === s.id) showView(v);
    },
  });
</script>

<div class="wizard">
  <header class="top">
    <div class="bar">
      <Logo size={26} withName={!phone} />
      <span class="setup">{t('setup.title')}</span>
      {#if configured}
        <span class="skip">
          {#if phone}
            <Button variant="ghost" size="lg" aria-label={t('setup.skip')} onclick={toDashboard}>
              {t('setup.skip.short')}
            </Button>
          {:else}
            <Button onclick={toDashboard}>{t('setup.skip')}</Button>
          {/if}
        </span>
      {/if}
    </div>
    {#if phone}
      <div class="hsteps">
        <Stepper steps={shown.map((s) => t(s.label))} current={index} orientation="horizontal" />
      </div>
    {/if}
  </header>

  <div class="body">
    {#if !phone}
      <aside class="side">
        <Stepper steps={shown.map((s) => t(s.label))} current={index} onSelect={(i) => goTo(shown[i]!.id)} />
      </aside>
    {/if}
    <main class="main">
      <div class="intro">
        <h1 class={phone ? 'text-title' : 'text-display'} tabindex="-1" bind:this={heading}>
          {view?.title ?? t(step.title)}
        </h1>
        <p class={phone ? 'lead-sm' : 'text-body-lg'}>{view?.lead ?? t(step.lead)}</p>
      </div>
      {#key step.id}
        {#await loadStep(step)}
          <Skeleton lines={4} announce />
        {:then { default: Step }}
          <Step {...stepProps(step)} />
        {:catch}
          <Banner tone="danger" title={t('route.loadFailed.title')}>
            {t('route.loadFailed.body')}
            {#snippet actions()}
              <Button onclick={() => location.reload()} icon="refresh">{t('route.loadFailed.reload')}</Button>
            {/snippet}
          </Banner>
        {/await}
      {/key}
    </main>
  </div>

  <footer class="foot">
    <Button size="lg" icon="chevron-left" disabled={(index === 0 && !view?.back) || busy} onclick={back}>
      {t('setup.back')}
    </Button>
    {#if !phone}
      <span class="hint">{t(last ? 'setup.footer.applyHint' : 'setup.footer.hint')}</span>
    {/if}
    <span class="next">
      {#if last}
        <Button variant="primary" size="lg" icon="check" disabled={!canNext} onclick={() => void next()}>
          {t('setup.apply')}
        </Button>
      {:else}
        <Button
          variant="primary"
          size="lg"
          iconEnd="chevron-right"
          disabled={!canNext}
          onclick={() => void next()}
        >
          {t('setup.next', { step: view?.next ?? t(following!.label) })}
        </Button>
      {/if}
    </span>
  </footer>
</div>

<style>
  .wizard {
    min-height: 100dvh;
    display: flex;
    flex-direction: column;
    background: var(--bg);
    color: var(--ink);
  }
  .top {
    flex-shrink: 0;
    background: var(--surface);
    border-bottom: 1px solid var(--border);
  }
  .bar {
    height: 64px;
    box-sizing: border-box;
    padding: 0 28px;
    display: flex;
    align-items: center;
    gap: 12px;
  }
  .setup {
    font-size: 14px;
    font-weight: 600;
    color: var(--ink-muted);
    padding-left: 12px;
    border-left: 1px solid var(--border);
  }
  .skip {
    margin-left: auto;
  }
  .body {
    flex: 1;
    display: flex;
    min-height: 0;
  }
  .side {
    width: 280px;
    flex-shrink: 0;
    box-sizing: border-box;
    background: var(--surface);
    border-right: 1px solid var(--border);
    padding: 28px 20px;
  }
  .main {
    flex: 1;
    min-width: 0;
    max-width: 1040px;
    box-sizing: border-box;
    padding: 36px 48px;
    display: flex;
    flex-direction: column;
    gap: 24px;
  }
  .intro {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  h1 {
    margin: 0;
    outline: none;
  }
  .intro p {
    margin: 0;
    color: var(--ink-muted);
  }
  .lead-sm {
    font-size: 14px;
    line-height: 20px;
  }
  .foot {
    position: sticky;
    bottom: 0;
    flex-shrink: 0;
    min-height: 76px;
    box-sizing: border-box;
    padding: 0 48px;
    display: flex;
    align-items: center;
    gap: 12px;
    background: var(--surface);
    border-top: 1px solid var(--border);
  }
  .hint {
    flex: 1;
    text-align: center;
    font-size: 13px;
    color: var(--ink-muted);
  }

  @media (max-width: 639.98px) {
    .bar {
      height: 56px;
      padding: 0 4px 0 16px;
      gap: 10px;
    }
    .setup {
      font-size: 17px;
      color: var(--ink);
      padding-left: 0;
      border-left: 0;
    }
    .hsteps {
      padding: 0 16px 12px;
    }
    /* As in M-Wizard: bars only; "Step 3 of 8" and the heading name the step, screen readers still get it. */
    .hsteps :global(li > span:last-child) {
      position: absolute;
      width: 1px;
      height: 1px;
      overflow: hidden;
      clip-path: inset(50%);
    }
    .main {
      padding: 16px;
      gap: 12px;
    }
    .intro {
      gap: 4px;
    }
    .foot {
      min-height: 0;
      padding: 12px 16px;
      gap: 10px;
      box-shadow: 0 -4px 12px rgb(15 23 42 / 0.06);
    }
    .next {
      flex: 1;
      display: grid;
    }
  }
</style>
