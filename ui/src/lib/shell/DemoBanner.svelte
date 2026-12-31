<!--
  @component
  Demo build only: a strip above everything saying no real router is behind this page, with "Restart demo"
  (restores the fixtures and signs out). Signed in, it also offers "Try safe apply", which stages a harmless
  labelled Wi-Fi change so the apply flow can be tried. Links (#74): how to install Orbo (the landing page's
  install section, one level up on GitHub Pages) and the source code. Plain links: nothing is fetched.
  On phones only the install link shows, and only before sign-in; below 420 px, signed in, "Restart demo"
  shows its icon only.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';

  interface Props {
    onRestart: () => void;
    /** Shown while signed in. */
    onTryApply?: () => void;
  }

  let { onRestart, onTryApply }: Props = $props();

  const REPO = 'https://github.com/homelabki/Orbo';

  // Below 420 px, signed in, both buttons do not fit next to the title with every font: "Restart demo"
  // keeps its name for assistive tech but shows only its icon.
  let narrow = $state(false);
  $effect(() => {
    const mq = window.matchMedia('(max-width: 419.98px)');
    const update = () => (narrow = mq.matches);
    update();
    mq.addEventListener('change', update);
    return () => mq.removeEventListener('change', update);
  });
</script>

<div class={['demo', !!onTryApply && 'signed']} role="region" aria-label={t('demo.label')}>
  <Icon name="info" />
  <p><strong>{t('demo.title')}</strong> <span class="body">{t('demo.body')}</span></p>
  <a class="link" href="../#install">{t('demo.install')}</a>
  <a class="link source" href={REPO} target="_blank" rel="noopener noreferrer">{t('demo.source')}</a>
  {#if onTryApply}
    <Button size="sm" variant="ghost" icon="check" onclick={onTryApply}>{t('demo.tryApply')}</Button>
  {/if}
  <Button
    size="sm"
    variant="ghost"
    icon="refresh"
    iconOnly={narrow && !!onTryApply}
    title={narrow && onTryApply ? t('demo.restart') : undefined}
    onclick={onRestart}
  >
    {t('demo.restart')}
  </Button>
</div>

<style>
  :global(:root[data-demo='true']) {
    --demo-h: 48px;
  }
  .demo {
    position: sticky;
    top: 0;
    z-index: 35;
    display: flex;
    align-items: center;
    gap: 10px;
    height: var(--demo-h);
    padding: 0 12px 0 16px;
    background: var(--accent-tint);
    color: var(--accent-ink);
    border-bottom: 1px solid var(--border);
    font-size: 13px;
  }
  p {
    flex: 1;
    min-width: 0;
    margin: 0;
    line-height: 18px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .body {
    color: var(--ink);
  }
  .link {
    display: inline-flex;
    align-items: center;
    flex: none;
    min-height: 32px;
    padding: 0 6px;
    border-radius: var(--radius-sm);
    color: var(--accent-ink);
    font-weight: 600;
    text-decoration: underline;
    text-underline-offset: 2px;
    white-space: nowrap;
  }
  .link:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  @media (pointer: coarse) {
    .link {
      min-height: 44px;
    }
  }
  /* Phones: no room for everything. The source link is on the landing page; the install link shows
     on the sign-in screen (where a visitor starts) and gives way to "Try safe apply" once signed in. */
  @media (max-width: 639.98px) {
    .body,
    .source,
    .signed .link {
      display: none;
    }
  }
</style>
