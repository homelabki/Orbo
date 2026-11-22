<!--
  @component
  The Orbo mark (Satellite O) with an optional lowercase wordmark. At 16 px it switches to the heavier favicon drawing.
  `tone="mono"` draws it in currentColor; `cutout` is the ground color behind the satellite.
-->
<script lang="ts">
  import { t } from '$i18n';

  interface Props {
    size?: number;
    withName?: boolean;
    tone?: 'accent' | 'mono';
    cutout?: string;
    class?: string;
  }

  let {
    size = 24,
    withName = false,
    tone = 'accent',
    cutout = 'var(--surface)',
    class: cls,
  }: Props = $props();

  const ring = $derived(tone === 'mono' ? 'currentColor' : 'var(--accent)');
  const small = $derived(size <= 16);
</script>

{#snippet mark()}
  <svg
    width={size}
    height={size}
    viewBox="0 0 64 64"
    role={withName ? undefined : 'img'}
    aria-label={withName ? undefined : t('app.name')}
    aria-hidden={withName ? 'true' : undefined}
    focusable="false"
  >
    <circle cx="32" cy="32" r="22" fill="none" stroke={ring} stroke-width={small ? 9 : 7} />
    <circle
      cx={small ? 49 : 48.5}
      cy={small ? 15 : 15.5}
      r={small ? 9 : 7.5}
      fill={ring}
      stroke={cutout}
      stroke-width="4"
    />
  </svg>
{/snippet}

{#if withName}
  <span class={['logo', cls]} style:gap="{Math.round(size * 0.4)}px">
    {@render mark()}
    <span class="wordmark" style:font-size="{Math.round(size * 0.75)}px">orbo</span>
  </span>
{:else}
  {@render mark()}
{/if}

<style>
  .logo {
    display: inline-flex;
    align-items: center;
  }
  .wordmark {
    font-weight: 700;
    letter-spacing: -0.02em;
    line-height: 1;
  }
</style>
