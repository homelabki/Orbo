<!--
  @component
  install space (#210): the one confirmation before a package install. While `open`, it asks the
  router what the install takes (`check`, see install-space.ts) and:
  - `ok` / `unknown`: with `ask` (default) shows the usual "Install …?" dialog; without `ask` calls
    `onConfirm` at once (installs that never asked before, like a package from the Packages list);
  - `warn` (the flash would be 90 % full or more): the dialog with used now → after and free left,
    and "Install anyway";
  - `block` (it does not fit): the dialog says so, with no Install button.

    <InstallConfirm open={!!pending} title={…} check={() => checkInstallSpace(backend, { packages })}
      onConfirm={start} onCancel={() => (pending = null)} />
-->
<script lang="ts">
  import { untrack, type Snippet } from 'svelte';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { formatSize } from './describe';
  import { spaceFigures, type SpaceCheck } from './install-space';

  interface Props {
    open: boolean;
    /** Asks the router; called each time the dialog opens. */
    check: () => Promise<SpaceCheck>;
    /** Always confirm (default). false: only when space is short. */
    ask?: boolean;
    title: string;
    description?: string;
    onConfirm: () => void;
    onCancel: () => void;
    /** Extra notes under the description (e.g. "needs internet access"). */
    children?: Snippet;
  }

  let { open, check, ask = true, title, description, onConfirm, onCancel, children }: Props = $props();

  let result = $state.raw<SpaceCheck | null>(null);
  let seq = 0;

  $effect(() => {
    if (!open) {
      seq++;
      result = null;
      return;
    }
    const n = ++seq;
    result = null;
    void untrack(check).then((r) => {
      if (n !== seq) return;
      result = r;
      if (!untrack(() => ask) && (r.level === 'ok' || r.level === 'unknown')) {
        seq++;
        onConfirm();
      }
    });
  });

  const level = $derived(result?.level);
  const fig = $derived(result?.estimate ? spaceFigures(result.estimate) : null);
  const shown = $derived(open && (ask || level === 'warn' || level === 'block'));

  function confirm() {
    seq++;
    onConfirm();
  }
</script>

<Modal open={shown} onClose={onCancel} icon="packages" {title} {description}>
  {@render children?.()}
  {#if !result}
    <p class="note" role="status">{t('install.space.checking')}</p>
  {:else if level === 'warn' && fig}
    <Banner tone="warning" title={t('install.space.warnTitle', { pct: fig.pctAfter })}>
      {t('install.space.warnBody')}
    </Banner>
  {:else if level === 'block'}
    <Banner tone="danger" title={t('install.space.blockTitle')}>
      {fig
        ? t('install.space.blockBody', { needed: formatSize(fig.needed), free: formatSize(fig.freeNow) })
        : t('install.space.blockBodyNoSize')}
    </Banner>
  {/if}
  {#if fig && (level === 'warn' || level === 'block')}
    <dl class="figures">
      <dt>{t('install.space.used')}</dt>
      <dd>
        {t('install.space.usedValue', {
          now: formatSize(fig.usedNow),
          after: formatSize(fig.usedAfter),
          pctNow: fig.pctNow,
          pctAfter: fig.pctAfter,
        })}
      </dd>
      {#if level === 'warn'}
        <dt>{t('install.space.freeAfter')}</dt>
        <dd>
          {t('install.space.freeValue', { free: formatSize(fig.freeAfter), total: formatSize(fig.total) })}
        </dd>
      {/if}
    </dl>
    <Meter
      value={Math.min(100, fig.pctAfter)}
      label={t('install.space.meter', { pct: fig.pctAfter })}
      tone={level === 'block' ? 'danger' : 'warning'}
    />
  {/if}
  {#snippet footer()}
    {#if level === 'block'}
      <Button onclick={onCancel}>{t('install.space.close')}</Button>
    {:else}
      <Button onclick={onCancel}>{t('install.cancel')}</Button>
      <Button variant="primary" icon="arrow-down" disabled={!result} onclick={confirm}>
        {level === 'warn' ? t('install.space.anyway') : t('install.confirm')}
      </Button>
    {/if}
  {/snippet}
</Modal>

<style>
  .note {
    margin: 0;
    color: var(--ink-muted);
  }
  .figures {
    display: grid;
    grid-template-columns: auto 1fr;
    gap: 4px 12px;
    margin: 12px 0 8px;
  }
  dt {
    color: var(--ink-muted);
  }
  dd {
    margin: 0;
    font-variant-numeric: tabular-nums;
  }
</style>
