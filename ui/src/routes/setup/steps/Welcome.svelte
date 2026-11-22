<!--
  Placeholder: replaced by its own issue (detected device, restore from backup). See ../README.md for the step API.
  It already asks what this router will be, because mesh node mode must be known before the Port roles step.
-->
<script lang="ts">
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Icon from '$lib/components/Icon.svelte';
  import type { StepProps, WizardMode } from '../steps';

  let { mode, setMode, onValid }: StepProps = $props();

  $effect(() => onValid(true));

  const choices: { mode: WizardMode; icon: IconName; title: string; text: string }[] = [
    { mode: 'router', icon: 'internet', title: t('setup.mode.router'), text: t('setup.mode.router.text') },
    { mode: 'meshNode', icon: 'mesh', title: t('setup.mode.meshNode'), text: t('setup.mode.meshNode.text') },
  ];
</script>

<fieldset class="choices">
  <legend class="text-heading">{t('setup.mode.label')}</legend>
  {#each choices as c (c.mode)}
    <label class={['choice', mode === c.mode && 'on']}>
      <input
        type="radio"
        name="setup-mode"
        class="sr-only"
        value={c.mode}
        checked={mode === c.mode}
        onchange={() => setMode(c.mode)}
      />
      <span class="ico"><Icon name={c.icon} size={22} /></span>
      <span class="txt">
        <span class="title">{c.title}</span>
        <span class="sub">{c.text}</span>
      </span>
    </label>
  {/each}
</fieldset>

<style>
  .choices {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
    margin: 0;
    padding: 0;
    border: 0;
    min-width: 0;
  }
  legend {
    padding: 0;
    margin-bottom: 10px;
  }
  .choice {
    display: flex;
    align-items: center;
    gap: 14px;
    min-width: 0;
    padding: 16px;
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    color: var(--ink);
    cursor: pointer;
  }
  .choice:hover {
    border-color: var(--border-strong);
  }
  .choice:has(:focus-visible) {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .choice.on {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    padding: 15px;
  }
  .ico {
    width: 44px;
    height: 44px;
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
  }
  .on .ico {
    background: var(--accent);
    color: var(--on-accent);
  }
  .txt {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .title {
    font-weight: 700;
    font-size: 15px;
    line-height: 20px;
  }
  .sub {
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  @media (max-width: 639.98px) {
    .choices {
      grid-template-columns: minmax(0, 1fr);
    }
  }
</style>
